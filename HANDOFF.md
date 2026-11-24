# Implementation handoff

## Current state

Keep this block short (about 3 KB): what the next agent needs today. Durable findings belong in `.agents/skills`, decided design in DESIGN.md, and history in the log below and in `docs/archive/HANDOFF.md` (planning through step 8 and sidebar badge/mode work).

- **Last verified step** — Step 12 (Find in files). Added `WorkspaceSearchEngine` in `EditorCore` (literal/regex, case, whole-word, include/exclude globs with `{a,b}`/`**`, `.gitignore` via `git ls-files -z --cached --others --exclude-standard` + non-Git `.gitignore` walk fallback, always excluding `.git`/`.pre`, skipping binary and >2 MiB files via `TextFile.decodeForSearch`, searching live unsaved open buffers, streaming grouped matches with prompt cancellation, plus Step 16 AFM3 hooks `SearchQueryProposal` / `SearchModelContext` / `SearchModelReordering`). Added dynamic `Find` smart entry (`⇧⌘F`, `Edit › Find › Find in Files…`, `magnifyingglass.circle`) opening as a popup by default like Settings and expandable into splits, with match highlighting (`NSTextView.showFindIndicator`), popup/split/location-memory opening, and Back (`⌃⌘←`) return. Follow-up: default Find result opening mode is configurable via `find.openResultIn` (`automatic` default — main area from a Find popup, popup from a docked Find view — plus strict `popup`, `mainArea`, and `split` overrides; already-open panes focus in place), noted in `PLAN.md` Step 16 for possible adaptive/AFM3 refinement; added an architectural popup cursor occlusion shield (`PopupCursorShield.swift`: `@Environment(\.isOccludedByPopup)`, `PopupOccludableView`, `PopupEventOcclusionGuard`, `.popupSafeTextSelection()`, `EditorScrollView`, and guarded `EditorTextView` super calls) eliminating all recurring I-beam cursor flashes over floating popups (verified 25+ → 0 stray flashes in 1px vertical sweeps while preserving I-beam on active popup fields/editors) and fixed CA popup opener focus handoff (`FindSearchField.canAutoFocus`). Replaced AppKit's legacy `NSTextFinder` bar with a modern in-page `EditorFindBar` + `DocumentSearch` engine matching `FindInFilesView` (`Aa`/`ab`/`.*` pills, `∧`/`∨` nav, collapsible Replace row, `.find` pasteboard, `SyntaxLayoutManager` match highlights) mounted above `TextEditorView` so the bottom separator covers the full pane width including `LineNumberGutter`. Unified input bar now exposes `Find in Page…` (renamed from `Find…`) and `Find in Files…` at the top for `/find` and offers `Find “<query>” in Page` / `Find “<query>” in Files` actions for typed text and explicit `find in page <term>` / `find in files <term>` prefixes. 311 EditorCore tests in 33 suites passed; signed `build/Pre.app` verified end to end.
- **Popup placement** — Popups open by origin (`SwipeController.Popup.Origin`): sidebar rows grow from the row; keyboard/menu opens center on the main area in the upper third; opens from inside a view (Find results, Changes/explorer "Open as Popup") go beside the source view, level with the click; both fade in with a 96% zoom and no travel, and a Find in Files match opens in Find-in-page mode (same query/options, match active; no `showFindIndicator` flash, human's choice 2026-11-24).
- **Next** — Begin PLAN.md step 13 (Terminal smart entries and archive): confirm SwiftTerm builds with the Command Line Tools, embed it on a PTY using the captured login-shell environment and main folder as working directory, expose running terminals as persistent smart entries (with idle vs. running left-swipe close confirmation and Exited/Rerun state for commands), add `$` in the unified input box, save past terminals to a per-workspace archive in `.pre/`, and expose a run-in-terminal API for tasks (step 14) and agent sign-in (steps 18–19).
- **Plan order** — Reordered 2026-11-23: core editor (steps 9–15: settings, commands, editing, layout/file ops, find, terminal, tasks, worktrees), then AFM3 (16), then agents (17–20). See PLAN.md. Private repo `icui/pre` (`origin`, SSH).
- **Agent CLI policy** — **Never send automated prompts through the user's subscription-backed `claude`/`codex` CLIs** during development or tests (burns quota and may violate provider terms). Use offline `--help`/`--version`/schema inspection and fixture scripts/streams; leave live runs with real accounts to the human.
- **Verification budget** — Numbers before pictures, cropped captures, and hand a visual problem to the human after three build-and-look rounds (native-editor skill). Quit Pre at the end of every agent task.
- **Decisions to keep** — Sidebar icons gray; color means state only. Every spring has bounce 0; card content never scales above 1; UI zoom-ins use Core Animation (`CoreAnimationCardOpener`). Left swipe on a persistent entry latches Hide (Remove for a reference). Input box in the main area's title bar (`⌘K`, `:` for Go to Line, Esc returns focus through `WorkspaceWindowModel.escape()`). One window per main folder, references in `.pre/references.json`, layout/splits in `.pre/main-area.json` (v1, optional `state.layout.fractions`). Editor uses TextKit 1 (`NSLayoutManager.allowsNonContiguousLayout = true`) with side-by-side `LineNumberGutter`. Bundle ID `dev.ccui.pre`, identity "Pre Local Signing", target macOS 26 (gate 27 APIs with `#available`).
- **Toolchain** — macOS 27.2.1, Command Line Tools, Swift 6.4.2, SDK 27.2. `@State`, `@Entry` and `#Preview` don't compile here (native-editor skill).
- **Open questions** — See DESIGN.md Open questions.

**Needs human check (carried forward)**
- Popup origins: fade + 96% zoom (no travel) for ⌘, / ⇧⌘F / Find results; Find in Files matches opening with the in-page Find bar (focus stays in text); whether command/view popups should fade out in place instead of shrinking into their row.
- Step 12 / In-page Find: Find in Page (`⌘F` / `⌥⌘F`) visual polish, light-mode highlight contrast, Replace / Replace All undo feel, and narrow-split ergonomics alongside Find in Files popup/split visual polish in light and dark mode (yellow match highlight contrast, `Aa`/`ab`/`.*` capsule pills, collapsible filter bar, uniform hover row height); `find.openResultIn` default Popup vs. Main Area/Split ergonomics (`⇧⌘F`, `↑`/`↓`, `Return`, `⌥Return`, `⌘Return`, `⌃⌘←`); confirm no I-beam cursor flashes across thin gaps on popups over an open editor.
- Step 11b: `NSAlert` sheet feel for New File / New Folder / Rename (and Trash confirmation on unsaved files) in light & dark mode; Reveal in Finder opening Finder cleanly; explorer header New File / New Folder icons in light mode; `⌘Z`/`⇧⌘Z` coordination between text edits, file operations, and sidebar close.
- Step 11: matching-bracket highlight contrast in light and dark mode; Return/Tab/Shift-Tab feel with hardware keyboard and IME marked text; `⌃⌘←`/`⌃⌘→` vs. view-history buttons; line-number gutter with word wrap in popups mid-zoom and light mode.
- Step 10: hardware dead keys and marked-text composition when starting from Home or a selectable read-only patch; keyboard navigation with VoiceOver.
- Popup opening shows no extra flying row title (explorer list and sidebar sources).
- Physical trackpad: swipe spring-back and sidebar toggle settle without bounce; swipe after a drop; Hide latch feels like Save/Discard; normal-speed opening/minimize feel; hovering, clicking, and starting a right-swipe on the full-height trailing Git status badge hit area vs. the row body; button-only hover pin/unpin icon swap, leading-icon pill click feel, and persistent-entry drag-to-sort feel (reordering inside sidebar vs. dragging out to main area).
- Proxy icon doesn't flash when collapsing the sidebar; window dragging by the title bar.
- Disk sync against real agent or Git workflows; disk banner in light mode and narrow popups.
- Light mode: Git colors, highlight colors (teal, orange) on real projects, selected-row file badge, clickable Git badge hover pill, leading hover pin/unpin icon & pill, persistent drag-sort insertion indicator, in-window two-column Settings popup & docked view.
- Changes: Fetch/Pull/Push icons and the Merging row; a real authenticated remote (HTTPS keychain, SSH key with passphrase).
- Finder double-click launch shows no unexpected filesystem prompts.
- Step 8 / 18: When ready on your own account at Step 18, optionally verify a live Claude `Edit` + `--resume` + host `can_use_tool` run.

## Log

Older entries are in `docs/archive/HANDOFF.md`.

## Step 12 follow-up (7) · Find in Page & Find in Files actions in unified input bar · 2026-11-24

**Request** — Add Find in Page and Find in Files actions to available commands so both are accessible through the top input bar (human confirmed: rename `Find…` to `Find in Page…` everywhere, and support both standalone commands and query-seeded `"Find ‘<query>’ in Page"` / `"Find ‘<query>’ in Files"` actions).

**Changed**
- `Sources/EditorCore/CommandRegistry.swift`: renamed `EditorCommand.find` to `"Find in Page…"` (applies to `Edit › Find`, Settings keybindings, and the top input bar), declared `["query"]` arguments for `.find` alongside `.findInFiles`, and added `UnifiedFindAction` + `CommandRegistry.findActions(for:commandsOnly:canFindInPage:canFindInFiles:)` handling explicit `find in page <term>` / `find in files <term>` prefixes (with or without `/`) and non-command fallback query actions.
- `Sources/Pre/FileBuffer.swift`: extended `presentFindBar(showReplace:query:)` to accept an optional query, sync `.find` pasteboard, immediately jump to the nearest match, and focus the Find bar query field.
- `Sources/Pre/UnifiedMatches.swift`: guaranteed deduped availability of standalone `Find in Page…` (when `activeEditorBuffer != nil`) and `Find in Files…` (when `mainFolder != nil`) with a small non-empty query boost so `/find` ranks them ahead of `Find Next`/`Find Previous`, prepended explicit prefixed Find actions, and appended fallback `Find “<query>” in Page` (`<file> · Find in Page`) and `Find “<query>” in Files` (`<workspace> · Find in Files`) before `Create <query>`.
- `Tests/EditorCoreTests/CommandRegistryTests.swift`: added `findCommandsAndUnifiedFindActions` covering command titles, arguments, fuzzy scoring, availability gating, `/` commands-only behavior, and explicit vs. fallback actions.

**Verification**
- `scripts/test.sh --no-parallel`: **311 tests in 33 suites passed** (7.913 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app` on this repo via System Events:
  - `Edit › Find` shows `Find in Page…` (`true`) and `Find in Files…` (`true`).
  - `⌘K` → `/find` ranks `Find in Page…` #1 and `Find in Files…` #2 above `Find Next` / `Find Previous`.
  - `⌘K` → `find in page` ranks `Find in Page…` #1.
  - `⌘K` → `presentFindBar` shows `Find “presentFindBar” in Page` (`SKILL.md · Find in Page`) #1, `Find “presentFindBar” in Files` (`pre · Find in Files`) #2, `Create presentFindBar` #3; pressing Return opened the in-page Find bar and focused `PreEditorFindQueryField` with value `presentFindBar`.
  - `⌘K` → `/find in files presentFindBar` shows `Find “presentFindBar” in Files` #1; pressing Return opened Find in Files and focused `PreFindQueryField` with value `presentFindBar`.
  - Quit Pre cleanly (`pgrep -x Pre` empty).

**Needs human check** — Confirm the top input bar ordering when typing arbitrary text (`Find “<query>” in Page` / `Find “<query>” in Files` ahead of `Create <query>`) and the `"Find in Page…"` menu title feel right.

**Note** — Uncommitted per standing rule.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 follow-up (6) · Find in Files opens matches in Find-in-page mode · 2026-11-24

**Request** — The yellow `showFindIndicator` flash in Find-result popups could only fire after the Core Animation opener hands the text view to the live card (moving the view dismisses the indicator). After trying to shorten that wait (synchronous settle, deferring the flash to `textViewDidMoveToWindow`, handing off at 95% spring progress: ~0.43 s from click to flash, still too long), the human chose to keep Core Animation, drop the flash, and open matches in Find-in-page mode instead.

**Changed**
- `Sources/Pre/FileBuffer.swift`: `revealSearchMatch(line:column:length:query:lineFraction:)` copies the Find in Files query and options (`Aa`, `ab`, `.*`) into the buffer's `EditorFindState`, presents the bar, selects the match (scrolling it level with the click via `lineFraction` in popups), and makes it the active match with `updateFindMatches(jumpToNearest: false)`. Focus stays in the text, not the Find field.
- `Sources/Pre/WorkspaceWindow.swift`: `openSearchMatch` calls it (now and again after 80 ms, once the bar has pushed the text down); no indicator. Removed `whenPopupSettles` from the model and `SwipeController` (it existed only for the flash). The flash-timing experiments were reverted and never committed.

**Verification**
- `swift build`; signed `build/Pre.app` on this repo. ⇧⌘F popup → "revealSearchMatch" → ↓ Return (opens in main area from a Find popup): `WorkspaceWindow.swift` showed the Find bar with the query and "1 of 1", line 1037 active-highlighted, focus `AXTextArea`. ⇧⌘F → ⌘Return to dock → clicked the `FileBuffer.swift` line-530 result at window y 179: popup 760×560 at (285, 48), Find bar with "1 of 1", line 530 drawn at y≈172 and active-highlighted. Quit Pre.
- Driving note: after launch, keystrokes can land in the unified input box or a restored editor. Open the folder with File › Open Recent through System Events and check `AXFocusedUIElement` before typing.

**Needs human check** — Whether the Find bar should take focus (so Return steps matches right away) instead of leaving it in the text; Esc in a popup now closes the Find bar before the popup.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 follow-up (5) · Popup open location by origin · 2026-11-24

**Request** — Popups opened by Settings, Find in Files and Find results reused the sidebar-row placement (beside the pointer at the row's height, growing out of the row). Pick a more intuitive location, with minimal travel for Find-result popups so the card doesn't fight the yellow `showFindIndicator` flash.

**Changed**
- `Sources/EditorCore/PopupPlacement.swift`: `commandFrame` (centered on the main area, upper third: ⅓ of the spare height above) and `besideFrame` (beside the source view on the roomier side so it stays visible; content centered vertically on the clicked point; centered on the main area when no side fits 420 pt or there's no view to avoid). Tests in `Tests/EditorCoreTests/PopupPlacementTests.swift` (2 new suites).
- `Sources/Pre/SwipeController.swift`: `Popup.Origin` (`.sidebar` unchanged, `.command`, `.view(source:avoiding:)`); `presentPopup(_:origin:)` → `presentPopupInPlace` opens at the resting frame with the `.paneOpen` (140 ms) spring: `.command` zooms from 97%, `.view` only fades (source frame == target). `viewOrigin(fallbackEntry:)` uses the pointer for mouse-triggered opens, else the fallback pane's center, and avoids the pane under that point (none when it's the popup being replaced). `whenPopupSettles(_:_:)` runs actions at `finishOpeningAnimation` (immediately under Reduce Motion or when not opening). Dismissal still shrinks into the sidebar row.
- `Sources/Pre/WorkspaceWindow.swift`: `presentCommandPopup` for `showSettings` / `showFindInFiles`; `presentViewPopup` for Find results, Changes "Open as Popup" and `openChanges(asPopup:)`. `openSearchMatch` in a popup scrolls the match level with the clicked result (`popupLineFraction`) and flashes `showFindIndicator` only after the popup settles.
- `Sources/Pre/FileBuffer.swift`: `goToLine(… lineFraction:)` (also carried by `PendingJump`). `Sources/Pre/FileExplorer.swift`, `Sources/Pre/GitWorkspace.swift`: "Open as Popup" uses the view origin.

**Verification**
- `scripts/test.sh`: 310 tests in 33 suites passed. (One earlier run hung idle in the ProcessRunner `toolResolverReports…` test while a second `swift test` waited on the `.build` lock; killed both and reran clean. Unrelated to this change.)
- Signed `build/Pre.app` on this repo, measured with System Events: ⇧⌘F popup 760×560 at window (285, 135), center x 665 vs main-area center 664 (the first build centered over the bounds including the sidebar icon column, 95 pt left; fixed with `centerX`). Docked Find (full main area) → clicked the line-1,014 result at window y 347 → popup 760×560 at (285, 48) already at its final frame 50 ms after the click, matched line drawn at y≈348. Quit Pre; `pgrep -x Pre` empty.
- Not exercised in the app: beside-placement with Find docked in a narrower split (unit-tested only), Settings ⌘, (same path as ⇧⌘F), explorer/Changes "Open as Popup".

**Fix after human check** — The human saw no flash and no visible animation on Find-result popups. (1) The 140 ms `.paneOpen` spring with the sidebar ramps (content fades over fraction 0.1–0.45) finished in ~30 ms, which read as a pop, and `.view` had no zoom. Both non-sidebar origins now zoom from 96% about the center using `Motion.spring` (0.42 s, critically damped), with `PopupOpenPresentation.fadesInPlace` stretching the fades to 0–0.6 for the surface and 0–0.7 for the content (`LayerState.fades`). (2) Settle actions ran inside `finishOpeningAnimation`, in the same pass that moves the shared text view from the CA host into the live card, and the move dismissed the indicator. They now run 50 ms later. Verified with `-PreSwipeDebug YES`: `settle queued` → `settle run 1` → `showFindIndicator` on the first-responder text view, and a capture just after shows the yellow indicator on the match in the settled popup. A capture at 0.6 s under `-PreAnimationScale 8` showed the card partly faded in at its final position.

**Needs human check** — Fade + 96% zoom feel for command and Find-result popups; the flash ~50 ms after settle; whether dismissing a command/view popup should fade in place instead of shrinking into its sidebar row.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 follow-up (4) · Modern in-page Find & Replace bar · 2026-11-24

**Request** — UI elements in Find in Page looked old (`NSTextFinder`); make it visually consistent with global Find in Files and fix the separator not covering the line-number gutter.

**Changed**
- `Sources/EditorCore/DocumentSearch.swift` (new) & `Tests/EditorCoreTests/DocumentSearchTests.swift` (new): pure UTF-16 in-document Find & Replace engine (`DocumentSearchOptions`, `findMatches` for literal/case/whole-word/regex with truncation cap, `nearestMatchIndex`/`nextMatchIndex`/`previousMatchIndex`/`exactMatchIndex` with wrap-around, and atomic `TextEdit` `replaceMatch`/`replaceAll` with regex `$1` backreferences and minimal span).
- `Sources/EditorCore/CommandRegistry.swift`: added `EditorCommand.findAndReplace` (`"Find and Replace…"`, `⌥⌘F`).
- `Sources/Pre/FindInFilesView.swift`: exposed `FindOptionButton`, `OccludableTextField`, and `FindSearchField` internally, adding optional `onShiftSubmit`, `onTab`, `onBacktab`, and `onRegisterField` hooks so in-page Find shares the exact same controls and `PopupCursorShield` behavior.
- `Sources/Pre/EditorFindBar.swift` (new): modern SwiftUI in-page Find & Replace bar (`EditorFindState` + `EditorFindBar`) matching `FindInFilesView` (`magnifyingglass`, borderless `FindSearchField`, clear button, monospaced match counter, `Aa`/`ab`/`.*` capsule, `∧`/`∨` capsule, close button, collapsible Replace row on `.background(.background.secondary)` with `Replace`/`All`, and orange regex error banner).
- `Sources/Pre/FileBuffer.swift`: disabled legacy `textView.usesFindBar`; added per-buffer `findState`, `.find` pasteboard sync, live match updates on edits (debounced above 200 KB), `showFindIndicator` stepping, undoable `Replace`/`Replace All`, Esc-dismiss in `EditorTextView.cancelOperation`, and binary-searched visible match pills in `SyntaxLayoutManager.drawBackground(forGlyphRange:at:)`.
- `Sources/Pre/MainArea.swift`: mounted `EditorFindBar` + full-width `Divider()` directly inside `FileEditor` above `TextEditorView`, so the separator covers the entire card width including `LineNumberGutter`.
- `Sources/Pre/WorkspaceWindow.swift` & `Sources/Pre/WorkspaceCommands.swift`: recognized `findState.ownsFirstResponder` in `activeEditorBuffer` and routed `Edit › Find` (`⌘F`, `⌥⌘F`, `⌘G`, `⇧⌘G`, `⌘E`) to `activeEditorBuffer` (with `NSTextFinder` fallback).
- `.agents/skills/native-editor/references/text-saving-disk.md`: documented the `EditorFindBar` architecture and why `NSTextView.usesFindBar` is avoided with a sibling `LineNumberGutter`.

**Verification**
- `scripts/test.sh --no-parallel`: **304 tests in 31 suites passed** (8.158 s), including 5 new `DocumentSearchTests`.
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly with zero new warnings.
- Verified live in signed `build/Pre.app` on `FileBuffer.swift`:
  - `⌘F` mounted `PreEditorFindBar` spanning the full card width (`x=392` toggle vs. `EditorTextView x=427.5`, covering the `47.5pt` gutter), auto-focused `PreEditorFindQueryField`, and matched `buffer` (`1 of 35`).
  - `Return` + `⌘G` stepped `1 of 35` → `3 of 35`; `Aa` toggled `3 of 35` → `2 of 25`; `⇧⌘G` stepped back to `2 of 35`; `⌥⌘F` opened the aligned Replace row (`PreEditorReplaceField`, `Replace`, `All`).
  - Cropped visual check (`build/screenshots/editor-find-bar.png`) confirmed full-width separator over the line-number gutter, matching capsule pills/spacing with `FindInFilesView`, and rounded yellow match highlight pills.
  - `Esc` dismissed the Find bar (`findBarPresent=false`) and restored focus to `AXTextArea`; quit Pre cleanly (`pgrep -x Pre` exited).

**Needs human check** — Confirm in-page Find & Replace visual polish and yellow highlight contrast in light and dark mode, Replace/Replace All undo feel, and narrow-split layout.

**Note** — Uncommitted per standing rule (alongside prior Step 12 follow-up (3)).

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 follow-up (3) · Contextual `automatic` default for `find.openResultIn` · 2026-11-24

**Request** — Commit the verified popup cursor occlusion fix (`084808d`), and add `automatic` as the default for `find.openResultIn` (open matches in the main area when Find is a popup, and as a popup when Find is a docked view).

**Changed**
- `Sources/EditorCore/SettingsSchema.swift`: added `FindResultOpenMode.automatic` + `FindResultOpenMode.resolved(findIsPopup:)` and updated `SettingKey.findOpenResultIn` to default to `"automatic"` (`["automatic", "popup", "mainArea", "split"]`).
- `Sources/Pre/WorkspaceWindow.swift`: added `isFindPresentedAsPopup` (`area.popup?.entry == SmartEntry.findID`) and `effectiveFindResultOpenMode`, wired into `openSearchMatch(_:match:placement:)`.
- `Sources/Pre/FindInFilesView.swift`: switched empty-state hint, `FindMatchRow` quick-open buttons, and `submitFromSearchField()` modifiers to `window.effectiveFindResultOpenMode` so hover buttons and shortcuts flip live when expanding/minimizing Find.
- `Tests/EditorCoreTests/SettingsTests.swift` & `PLAN.md`: updated `findOpenResultInSetting` to test `.automatic` default and `resolved(findIsPopup:)` across all modes, and updated Step 12/16 notes.

**Verification**
- `scripts/test.sh --no-parallel`: **299 tests in 30 suites passed** (8.174 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app` (`-PreSettingsPath /tmp/pre-auto-find-test.json`):
  - From `Popup: Find`: quick-open buttons show `["Open Match as Popup", "Open Match to the Right"]`; `Return` opens the match directly in the main area (`View: splits-and-drag.md`), dismissing the Find popup.
  - Expanding `Popup: Find` via `Expand to View` → `View: Find` flips quick-open buttons live to `["Open Match in Main Area", "Open Match to the Right"]`; `Return` opens the match as a popup (`cards=["View: Find", "Popup: PopupCursorShield.swift"]`) keeping `View: Find` intact underneath.
  - Quit Pre cleanly (`pgrep -x Pre` empty).

**Needs human check** — Confirm the contextual `automatic` open behavior (popup Find → view, docked Find → popup) feels natural alongside `⌥Return` / `⌘Return`.

**Note** — Uncommitted per standing rule; prior Step 12 follow-up is committed at `084808d`.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 follow-up (2) · Architectural popup cursor occlusion shield · 2026-11-24

**Request** — Popup cursor flashing to edit (`NSCursor.iBeam`) still occurred on thin gaps; solve the recurring popup cursor issue once and for all.

**Root cause**
- A 1px vertical `NSCursor.currentSystem` probe over `Popup: Find` above `FileBuffer.swift` reproduced 25+ single-pixel `IBEAM` flashes across the popup (including inside the popup header).
- `EditorTextView` called `super.mouseMoved(with:)` unconditionally and `super.cursorUpdate(with:)` for `NSTextView`'s own internal tracking areas (`event.trackingArea !== pointerArea`), causing AppKit's `NSTextView` to set `NSCursor.iBeam` behind the popup at every line/tracking boundary; `NSScrollView` also registered `documentCursor` cursor rects, and `.textSelection(.enabled)` in Git diffs/Settings created SwiftUI selectable-text cursor rects behind popups.

**Changed**
- `Sources/Pre/PopupCursorShield.swift` (new): introduced `@Environment(\.isOccludedByPopup)`, `PopupOccludableView` + `NSView.isInsideOccludedPopupRegion`, `PopupEventOcclusionGuard` (window-scoped local `NSEvent` monitor for `[.cursorUpdate, .mouseEntered, .mouseExited]` dropping events for occluded `PopupOccludableView` subtrees plus a z-order `hitTest` guard for `.cursorUpdate`/`.mouseEntered` so even future third-party `NSView`s cannot bleed cursors, while avoiding `.mouseMoved` where `event.trackingArea` throws `NSInternalInconsistencyException`), and `.popupSafeTextSelection()`.
- `Sources/Pre/FileBuffer.swift`: added `EditorScrollView` (`resetCursorRects()`/`cursorUpdate(with:)` no-ops, `documentCursor = nil`), guarded `EditorTextView`'s `cursorUpdate`/`mouseEntered`/`mouseMoved`/`mouseExited` on `!isInsideOccludedPopupRegion` and `target(at:) == .this`, and made `FillView` read `@Environment(\.isOccludedByPopup)` and conform to `PopupOccludableView`.
- `Sources/Pre/FindInFilesView.swift`: added `OccludableTextField: NSTextField, PopupOccludableView` reading `@Environment(\.isOccludedByPopup)`.
- `Sources/Pre/MainAreaTree.swift`, `PopupLayer.swift`, `MainArea.swift`: mounted `PopupEventOcclusionGuard`, set `.environment(\.isOccludedByPopup, ...)` on background `ViewLeaf`s and `CoreAnimationCardOpener`'s clone, and removed redundant manual `isOccluded` parameter plumbing.
- `Sources/Pre/GitWorkspace.swift`, `SettingsView.swift`, `WorkspaceWindow.swift`: replaced all 13 bare `.textSelection(.enabled)` modifiers with `.popupSafeTextSelection()`.
- `.agents/skills/native-editor/references/splits-and-drag.md`: documented the 4-layer `PopupCursorShield` pattern (for Step 13 `SwiftTerm`, Step 17 `Chat`, and future main-area views) and the `.mouseMoved` `event.trackingArea` pitfall.

**Verification**
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly with zero new warnings.
- Live `NSCursor.currentSystem` probes in signed `build/Pre.app` over `FileBuffer.swift`:
  - `Popup: Find` (1px vertical sweep `y=0...560`): `y=1...57: arrow` (header), `y=58...72: IBEAM` (`FindSearchField`), `y=73...560: arrow` (**0** stray `IBEAM` flashes, down from 25+).
  - `Popup: PopupCursorShield.swift` (File popup): header `arrow`, editor body `IBEAM`, return to header `arrow`, dimmed backdrop `arrow`.
  - After `Esc`: background `FileBuffer.swift` editor body returns `IBEAM`.
  - Quit Pre cleanly (`pgrep -x Pre` empty).

**Needs human check** — Sweep the pointer across Find, Settings, and File popups over an open editor and Git diff to confirm the cursor feels completely rock-solid with zero flashes.

**Note** — Uncommitted per standing rule; Step 12 baseline is committed at `57225f7`.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); make the `SwiftTerm` container conform to `PopupOccludableView` and read `@Environment(\.isOccludedByPopup)` from day one.

## Step 12 follow-up · Configurable default popup open & popup cursor fix · 2026-11-24

**Request** — Commit Step 12 (`57225f7`), make Find result default open mode strictly configurable with `Popup` default (noting possible adaptive/AFM3 handling in `PLAN.md`), and fix cursor flashing to I-beam on thin line gaps over a popup.

**Changed**
- `Sources/EditorCore/SettingsSchema.swift` & `Sources/Pre/SettingsView.swift`: added `FindResultOpenMode` (`popup`, `mainArea`, `split`) and `SettingKey.findOpenResultIn` (`find.openResultIn`, default `"popup"`, scope `.workspace`, rendered under General › Workspace as "Open Find Results In").
- `Sources/Pre/WorkspaceWindow.swift` & `Sources/Pre/FindInFilesView.swift`: updated `openSearchMatch` to resolve `.configuredDefault` strictly through `findResultOpenMode` (focusing already-open main-area panes in place rather than pulling them out of splits), flipped match-row quick-open icons (`rectangle`, `rectangle.center.inset.filled`, `rectangle.split.2x1`), `⌥`/`⌘` modifiers, context menus, and empty-state hints symmetrically, and gated `FindSearchField` auto-focus on `canAutoFocus` so `CoreAnimationCardOpener`'s temporary clone cannot steal focus during popup open handoff.
- `Sources/Pre/FileBuffer.swift`, `MainArea.swift`, `PopupLayer.swift`, `MainAreaTree.swift`: threaded `isOccluded` into `FillView` (returning `nil` from `hitTest(_:)` and resetting stale I-beam when occluded) and `EditorTextView.target(at:)`, plus `.allowsHitTesting(allowDividerHits)` on split dividers, preventing background editors and split dividers from flashing edit/resize cursors through thin SwiftUI gaps on floating popups.
- `PLAN.md`: documented `find.openResultIn` in Step 12 and added a Step 16 note to revisit adaptive/AFM3 result open placement.
- `Tests/EditorCoreTests/SettingsTests.swift`: added `findOpenResultInSetting` covering default, global/workspace layering, and invalid-value fallback.

**Verification**
- `scripts/test.sh --no-parallel`: **299 tests in 30 suites passed** (8.120 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app` (`-PreSettingsPath /tmp/pre-find-settings-test.json`):
  - `Edit › Find › Find in Files…` cleanly focuses `FindSearchField` after CA popup handoff; default (`popup`) shows `["Open Match in Main Area", "Open Match to the Right"]` and `Return` opens the match as a popup (`Popup: HANDOFF.md`) leaving the background pane untouched.
  - Updating `find.openResultIn` to `"mainArea"` live switches quick-open buttons to `["Open Match as Popup", "Open Match to the Right"]` and `Return` opens directly in the main area (`View: HANDOFF.md`).
  - `Pre › Settings…` shows `"Open Find Results In"` under General › Workspace.
  - Quit Pre cleanly (`pgrep -x Pre` empty) and removed temporary settings file.

**Needs human check** — Confirm cursor never flashes to I-beam while sweeping the pointer across thin gaps on Find/Settings popups over an open code editor, and evaluate strict `find.openResultIn` default feel.

**Note** — Uncommitted per standing rule; Step 12 baseline is committed at `57225f7`.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 · Find in files · 2026-11-24

**Request** — Proceed with PLAN.md step 12 (Find in files), with `⇧⌘F` opening a popup smart entry like Settings.

**Search approach, performance, and Step 16 AFM3 hook format**
- **Discovery & ignore rules**: Searches `[SearchRoot]` (main folder + reference folders). Always excludes `.git`, `.pre`, and `.DS_Store`. When `respectGitignore` is enabled, uses `git -C <root> ls-files -z --cached --others --exclude-standard` via `ProcessRunner.shared.run` (cancelled automatically with the search task); falls back to a filtered `FileManager` directory walk with a lightweight nested `.gitignore` parser (comments, `!` negation, trailing `/`, anchored paths) for non-Git folders or when `git` is unavailable.
- **Decoding & safety**: Reuses Step 3 encoding detection via `TextFile.decodeForSearch(_:)` (UTF-32/UTF-16/UTF-8 BOMs, `memchr` zero-byte check + strict UTF-8 validation, BOM-less UTF-16 LE/BE heuristic), skipping binary/unsupported files and files over `maxFileSizeBytes` (default 2 MiB) without SHA-256 or round-trip re-encode overhead. Searches in-memory `dirtyBufferTexts` for unsaved open buffers so live edits match before saving.
- **Matching & streaming**: Bounded `TaskGroup` worker pool (`min(cores, 8)`) with whole-file `NSString`/`NSRegularExpression` prefilter before line splitting (exact `LineIndex` `
`/`
`/`
` line numbers and 1-based UTF-16 columns). Streams `SearchStreamEvent` through `AsyncStream`; UI flushes the first matching file immediately and batches subsequent results every 16 files / 32 ms, cancelling prior runs immediately on query or filter edits.
- **Performance (release `build/Pre.app`, `-PreFindDebug YES`)**:
  - This repo (`pre`, 158 files, query `WorkspaceSearchEngine` / `searchText`): **16.3–21.8 ms** to first result, **24.0–32.4 ms** total (0 binary/large skipped).
  - Scratch large Git repo (2,000 Swift files / ~200,000 lines + 300 gitignored files + 1 binary PNG + 1 3 MB file, query `needle_match`): **33.4 ms** to first result, **89.1 ms** total (2,003 scanned, 80 files / 80 matches, 300 gitignored excluded, `binSkip=1`, `largeSkip=1`).
- **Step 16 AFM3 result format**: `SearchQueryProposal` (`question`, editable `proposedQuery`, `explanation`), `SearchModelContext` / `SearchModelFileSummary` (bounded per-file summaries: `key`, `relativePath`, `rootLabel`, `matchCount`, up to 5 matched `sampleLines` capped at 120 chars each — never whole files), and `SearchModelReordering` (`orderedKeys`, `reasons`; `apply(to:)` strictly reorders existing results without inventing files).

**Changed**
- `Sources/EditorCore/TextFile.swift`: added `TextFile.decodeForSearch(_:)`.
- `Sources/EditorCore/SmartEntry.swift` & `Sources/EditorCore/WindowFolders.swift`: added `.find` (`SmartEntry.findID`, `SmartEntry.find(pinned:badge:)`) and `WindowFolders.isFindShown`.
- `Sources/EditorCore/CommandRegistry.swift`: added `.findInFiles` (`"Find in Files…"`, `"Edit"`, `"cmd+shift+f"`, `arguments: ["query"]`).
- `Sources/EditorCore/WorkspaceSearch.swift` (new): `SearchRoot`, `SearchQuery`, `SearchMatch`, `SearchFileResult`, `SearchSummary`, `SearchError`, `SearchStreamEvent`, `GlobMatcher`, `GitIgnoreFilter`, `WorkspaceSearchEngine`, and Step 16 AFM3 hooks (`SearchQueryProposal`, `SearchModelFileSummary`, `SearchModelContext`, `SearchModelReordering`).
- `Sources/Pre/FindInFilesView.swift` (new): `SearchOpenPlacement`, `WorkspaceFindState`, `FindHeaderControls`, `FindInFilesView`, and `FindSearchField` (`NSTextField` with focus/select-all, `Esc`, `↑`/`↓`, `Return`, and `⌥Return` via `insertNewlineIgnoringFieldEditor:`).
- `Sources/Pre/FileBuffer.swift`: extended `goToLine(_:column:selectionLength:showFindIndicator:)` with `PendingJump` and native `NSTextView.showFindIndicator(for:)`, plus `selectedSingleLineText` for `⇧⌘F` prefill.
- `Sources/Pre/WorkspaceWindow.swift`, `MainArea.swift`, `PopupLayer.swift`, `SmartEntrySidebar.swift`, `WorkspaceCommands.swift`: wired `findViewState`, `showFindInFiles(query:)`, `openSearchMatch(_:match:placement:)`, `focusedLayoutEditorBuffer`, `searchRoots`, `dirtyBufferTexts`, `magnifyingglass.circle` symbol, header status/refresh controls, `Edit › Find › Find in Files…`, and `.pre/main-area.json` restore support for docked/pinned Find.
- `Tests/EditorCoreTests/WorkspaceSearchTests.swift` (new): 11 tests covering literal/case/whole-word/regex, invalid regex, globs & brace expansion, Git repo `.gitignore` + `.git`/`.pre` exclusion, non-Git filtered walk + negation, binary/large skips, Step 3 encodings, multi-root + unsaved buffer overrides, long-line preview windowing, stream cancellation, Step 16 AFM3 hooks, and `CommandRegistry`/`WindowFolders` wiring.
- `.agents/skills/native-editor/references/text-saving-disk.md`: noted `NSTextField` `insertNewlineIgnoringFieldEditor:` for `⌥Return` and `NSTextView.showFindIndicator(for:)`.

**Verification**
- `scripts/test.sh --no-parallel`: **298 tests in 30 suites passed** (8.209 s; 11 new `WorkspaceSearchTests` in 0.061 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app`:
  - `Edit › Find › Find in Files…` (`⇧⌘F`) opens Find as a popup centered over the editor with the query field focused; inspected cropped capture `build/screenshots/step12-find-popup.png` once.
  - Searched this repo and a 2,000-file scratch Git repo (timings above); refined query mid-stream (`search` → `searchText`) confirming cancellation with no stale results.
  - Opened matches in default location (`Return`), as a popup (`Open Match as Popup` AX button and `⌥Return`), and in a split beside an expanded Find view (`⌘Return` then `Open Match to the Right`, 2 `Close View` panes), and returned via `⌃⌘←` (Back).
  - Toggled Regex (`.*`) and File Filters (`Include`/`Exclude`/`.gitignore`), then quit Pre cleanly (`pgrep -x Pre` empty) and removed scratch files.

**Needs human check** — See Current state (Find popup/split light & dark visual polish, match highlight contrast, `showFindIndicator` animation, and keyboard ergonomics).

**Note** — Uncommitted per standing rule ("commit only when the human asks").

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 11b · Layout persistence and file operations · 2026-11-23

**Request** — Proceed with PLAN.md step 11b (save split proportions and open views in `.pre/main-area.json` and restore cleanly when files are gone; add New File, New Folder, Rename, Duplicate, Move to Trash, and Reveal in Finder with Finder-style undo and live rename tracking on open buffers and smart entries).

**Layout file format (`.pre/main-area.json`, version 1) & missing-file fallback**
- **Format**: backwards-compatible v1 JSON with `version: 1`, `recentFiles: [String]`, `state: { layout: { root, focusedView, nextViewID, histories, fractions? }, memory: { records } }`, `hidden`, `pinned`, `unpinned`, `persistentOrder`.
- **Split proportions**: `state.layout.fractions` is an optional dictionary (`[String: Double]`, omitted when all splits are default 0.5) keyed by `SplitGeometry.Divider.ID.key` (`"<oldestFirstViewID>:<oldestSecondViewID>"`, e.g. `"1:2": 0.66`). Kept outside `Node.split` so dragging dividers does not animate per frame through `MainAreaTree`'s `.animation(..., value: model.layout.root)`. When an inner split collapses (on close or missing-file prune), surviving ancestor splits migrate their saved proportion to the new divider ID.
- **Missing-file fallback**: `MainAreaStore.load` checks disk existence and type (`file:` requires non-directory or package; `folder:` requires directory) on `root`, `memory`, `histories`, and `recentFiles`. A missing file leaf collapses its immediate split and promotes the sibling while preserving outer split proportions; if all open views are gone, `WorkspaceWindowModel.open(main:)` falls back cleanly to the main folder explorer. Git entries (`persistent.changes`, `git-commit/...`, `git-diff/...`) are retained during synchronous restore and pruned by `pruneUnavailableGitEntries()` only if async `refreshGit()` confirms the folder is not a Git repository.

**Changed**
- `Sources/EditorCore/SplitGeometry.swift`: made `SplitGeometry.Divider.ID` public `Codable` with `first`, `second`, `key`, `init?(key:)`; exposed `MainAreaLayout.Node.oldestView` (internal) and `dividerIDs`.
- `Sources/EditorCore/MainAreaLayout.swift`: added persisted `fractions`, `splitFractions`/`splitFractionsCGFloat`, `splitFraction(for:)`, `setSplitFraction(_:for:)`, `resetSplitFraction(for:)`, `pruneHistories(keeping:)`, and outer-fraction migration in `removing(...)`.
- `Sources/EditorCore/MainAreaState.swift`: added `setSplitFraction`/`resetSplitFraction`, history pruning in `prune(keeping:)`, and file-vs-directory type checks in `MainAreaStore.exists(_:fileManager:)` (applied to `recentFiles` too).
- `Sources/EditorCore/SidebarClose.swift`: added `rename(entry:to:renamedEntry:)` and `remove(_:)`.
- `Sources/EditorCore/CommandRegistry.swift` & `Sources/Pre/CommandRouting.swift`: added `newFile` (`cmd+opt+n`), `newFolder` (`cmd+shift+n`), `renameFile`, `duplicateFile`, `moveToTrash`, `revealInFinder` (with structured `arguments` metadata and `"delete"` key support).
- `Sources/EditorCore/FileOperations.swift` (new): `FileOperationError`, `FileOperationRecord`, `FileOperationRedo`, `FileOperationSync`, `FileOperationUndoStack`, and `FileOperations` (`validateName`, `renameSelectionRange`, Finder-style `duplicateURL`, `createFile`, `createFolder`, case-only-safe `rename`, `duplicate`, `moveToTrash`, `restoreFromTrash`, lossless `applyUndo`/`applyRedo`, `renameChanges`, `folderRefresh`).
- `Sources/Pre/FileOperationsUI.swift` (new): target resolution, `NSAlert` + `StemSelectingTextField` sheets (pre-selecting filename stem before extension on Rename), unsaved-buffer Trash warning, immediate editor focus on New File & Rename, and window undo/redo coordination (`windowUndoTitle`/`windowRedoTitle`/`performWindowUndo`/`performWindowRedo`) interleaving file operations and sidebar close by sequence without touching `NSTextView` undo.
- `Sources/Pre/MainAreaTree.swift`: removed ephemeral `DividerSizes`; reads persisted `model.layout.splitFractionsCGFloat`, updates live on drag `.onChanged` (`persist: false`), and saves on `.onEnded` / accessibility adjustment (`persist: true`).
- `Sources/Pre/WorkspaceWindow.swift`, `PopupLayer.swift`, `MainArea.swift`: wired `fileOperationUndo`, `setSplitFraction`, `mainAreaContentID(for:fileModeOverride:)` (keying open file editors by `ObjectIdentifier(buffer)` to eliminate cross-fade teardown/focus loss on rename), non-caching missing-file `FileBuffer` guard, safe `followRenames` (buffers re-keyed first, never overwriting an already-moved healthy buffer), `applyLocalRename`, `removeItemsAtOrUnder`, `pruneUnavailableGitEntries`, window-scoped explorer `⌘⌫` local `.keyDown` monitor (never intercepting `NSTextView`), and `New File`/`New Folder` explorer header buttons.
- `Sources/Pre/FileExplorer.swift`, `SmartEntrySidebar.swift`, `WorkspaceCommands.swift`, `UnifiedMatches.swift`, `SidebarCloseUI.swift`, `GitWorkspace.swift`, `SwipeController.swift`: wired explorer/sidebar context menus, File menu & `⌘K` entries, Edit Undo/Redo delegation, quick-create routing, and popup rename metadata sync.
- `Tests/EditorCoreTests/`: added `FileOperationsTests.swift` (9 tests) and extended `MainAreaStateTests.swift` and `CommandRegistryTests.swift`.
- `.agents/skills/native-editor/references/`: folded the rename-transition buffer identity rule into `text-saving-disk.md` and the SwiftUI `List` `⌘⌫` monitor rule into `windows-and-explorer.md`.

**Verification**
- `scripts/test.sh --no-parallel`: **287 tests in 29 suites passed** (7.993 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app` against a scratch workspace (`/tmp/pre-step11b-test`):
  - **Split proportions & restore**: opened 3-pane split (`a.swift` | `b.swift` / `c.swift`), dragged both dividers to `0.661` / `0.340`, verified `.pre/main-area.json` saved `fractions: { "1:2": 0.6609..., "2:3": 0.3402... }`; quit and reopened -> pixel-for-pixel identical divider frames (`x=795`, `y=325`, widths `521`/`251`, heights `234`/`496`).
  - **Missing-file fallback**: quit with `-NSQuitAlwaysKeepsWindows YES`, deleted `b.swift`, relaunched -> restored window automatically, collapsed `b.swift` cleanly to `c.swift`, preserved outer divider at `x=795`; deleted `a.swift` and `c.swift`, relaunched -> fell back cleanly to main folder explorer with pruned Back/Forward history.
  - **New Folder & New File**: explorer header `New Folder` created `utils` and selected it; `⌥⌘N` targeted `pre-step11b-test/utils`, created `fresh.swift`, opened and immediately focused the editor (`focused=true`).
  - **Rename open unsaved file & keep editing**: typed `"// unsaved edit 1
"` (0 bytes on disk), ran `File › Rename…` (stem pre-selected: `fresh.swift` -> `renamed.swift`), waited 0.8 s past FSEvents -> header updated to `renamed.swift`, zero error/deleted banner, editor stayed `focused=true` with `"// unsaved edit 1
"`; typed `"// edit 2 after rename
"` + `⌘S` -> saved 41 bytes to `renamed.swift`, `fresh.swift` not recreated.
  - **Duplicate, Move to Trash, Undo & Redo**: `File › Duplicate` created `renamed copy.swift` (41 bytes); `File › Move to Trash` trashed it and set Edit menu to `Undo Move “renamed copy.swift” to Trash`; `⌘Z` restored it with intact 41 bytes (`Redo Move “renamed copy.swift” to Trash`); `⇧⌘Z` re-trashed it cleanly.
  - **Explorer `⌘⌫`, context menus, `⌘K`, Reveal in Finder**: verified `⌘⌫` in focused explorer trashed `a.swift` (`Undo Move “a.swift” to Trash`) and `⌘Z` restored it, while `⌘⌫` in a focused editor deleted to beginning of line without trashing the file; verified explorer header buttons (`build/screenshots/step11b-explorer-header.png` inspected once), explorer & sidebar context menus, `⌘K` matches, and `File › Reveal in Finder` enabled state.
- Quit Pre (`pgrep -x Pre` empty) and removed scratch workspace/Trash test files.

**Needs human check** — See Current state (`NSAlert` sheet feel and light-mode appearance for New File / New Folder / Rename / unsaved Trash confirmation; Reveal in Finder; explorer header buttons in light mode; `⌘Z`/`⇧⌘Z` ergonomics across text, file ops, and sidebar close).

**Note** — Uncommitted per standing rule ("commit only when the human asks"). Caught and fixed a real live-test race where SwiftUI's outgoing `.id(entry?.id).transition(.opacity)` view re-evaluated `buffer(for: oldURL)` right after a local rename, planting a missing-file failure that FSEvents then moved over the live unsaved buffer; resolved by keying `MainArea` file editors on `ObjectIdentifier(buffer)`, never caching missing-file failures, and guarding `followRenames` against overwriting healthy buffers.

**Next** — Begin PLAN.md step 12 (Find in files); see Current state.

## Step 11 · Editor essentials · 2026-11-23

**Request** — Proceed with PLAN.md step 11 (editor essentials: go to line, toggle comment, indent/outdent, auto-indent, indentation detection, line-number gutter, soft-wrap toggle, matching-bracket highlight, and Back/Forward across files).

**Shortcuts chosen (all registered in `CommandRegistry`, user-overridable)**
- Go to Line: `⌘L` (`cmd+l`, also `:line[:col]` in `⌘K` unified input; `Go › Go to Line…`)
- Toggle Comment: `⌘/` (`cmd+/`, `Edit › Toggle Comment`)
- Indent / Outdent: `⌘]` / `⌘[` (`cmd+]` / `cmd+[`, `Edit › Indent` / `Edit › Outdent`; also `Tab` / `⇧Tab` on multi-line selections)
- Toggle Word Wrap: `⌃⌘W` (`cmd+ctrl+w`, `View › Toggle Word Wrap`, per-buffer override cleared when `editor.wordWrap` setting changes)
- Previous / Next Cursor Position: `⌃⌘←` / `⌃⌘→` (`cmd+ctrl+left` / `cmd+ctrl+right`, `Go › Previous Cursor Position` / `Go › Next Cursor Position`; distinct from the pane header's Back/Forward view-history arrows)

**Gutter & TextKit 1 approach**
- TextKit 1 (`NSLayoutManager` with `allowsNonContiguousLayout = true`) paired with `EditorContainer` + side-by-side `LineNumberGutter` (`Sources/Pre/LineNumberGutter.swift`) backed by incremental UTF-16 `LineIndex`.
- `applyWordWrap` lays out only `textView.visibleRect` (`ensureLayout(forBoundingRect:in:)`) instead of full-container layout, and `EditorContainer` syncs wrapped text view width on layout and `NSView.frameDidChangeNotification` of `scrollView.contentView`.
- Matching-bracket highlights apply display-only `.backgroundColor` temporary attributes (`controlAccentColor` at 24% alpha) outside `textStorage(_:didProcessEditing:...)` (updated in `textViewDidChangeSelection` and `textDidChange`) so undo, selection, and marked text stay untouched.

**Changed**
- `Sources/EditorCore/LineIndex.swift`: added `lineAndColumn(at:)`, `contentRange(forLine:in:)`, and `offset(line:column:in:)`.
- `Sources/EditorCore/SyntaxLanguage.swift`: added `CommentTokens` (`line`, `block`) and `SyntaxLanguage.commentTokens` (reads language definition tokens for `.code`, returns `<!-- -->` for `.markup`/`.markdown`, `nil` for `.diff`).
- `Sources/EditorCore/EditorEditing.swift` (new): `GoToLineTarget.parse`, `IndentationStyle` + `IndentationStyle.detect(in:fallback:maxLines:)`, `TextEdit`, `EditorEditing.toggleComment` (line & block), `indent`, `outdent`, `autoIndentNewline`, `BracketMatch`, and `BracketMatcher.match`.
- `Sources/EditorCore/NavigationHistory.swift` (new): `NavigationLocation` and `NavigationHistory` (coalesces same-file cursor moves within 10 lines unless `forceNew`, records file switches and distant jumps, skips deleted/unreadable locations, tracks renames).
- `Sources/EditorCore/CommandRegistry.swift` & `Sources/Pre/CommandRouting.swift`: added `goToLine`, `toggleComment`, `indent`, `outdent`, `toggleWordWrap`; renamed cursor navigation to `previousCursorPosition`/`nextCursorPosition` (`Previous Cursor Position` / `Next Cursor Position`, `cmd+ctrl+left`/`cmd+ctrl+right`); added named arrow keys (`left`, `right`, `up`, `down`).
- `Sources/EditorCore/SettingsSchema.swift` & `Sources/EditorCore/SettingsStore.swift`: added language-scoped `editor.detectIndentation` (`Bool`, default `true`) and wired into `EditorSettings`.
- `Sources/Pre/LineNumberGutter.swift`: synced wrapped text view width on container resize and clip-view frame change.
- `Sources/Pre/FileBuffer.swift`: added indentation detection (`detectedIndentation`, `indentation`), per-buffer `wordWrapOverride` + `toggleWordWrap()`, non-contiguous layout + visible-rect wrap layout, `goToLine(_:column:)` with deferred `pendingJump` completed on `EditorTextView.viewDidMoveToWindow()` so cross-file menu jumps reliably scroll and focus, `toggleComment()`, `indent()`, `outdent()`, atomic `applyEdit(_:actionName:)`, matching-bracket temporary attribute highlights, `selectionChanged` / `becomeFirstResponder()` navigation reporting, and `EditorTextView` `insertTab` / `insertBacktab` / `insertNewline`.
- `Sources/Pre/WorkspaceWindow.swift`, `WorkspaceCommands.swift`, `PreApp.swift`: wired `navigationHistory`, `activeEditorBuffer`, `beginGoToLine()`, `goToLine(_:in:)`, `goToPreviousCursorPosition()`, `goToNextCursorPosition()`, `jump(to:)`, `GoCommands` (`Previous Cursor Position`, `Next Cursor Position`, `Go to Line…`), and `EditorCommands` (`Edit › Toggle Comment`, `Indent`, `Outdent`; `View › Toggle Word Wrap`).
- `Sources/Pre/UnifiedMatches.swift` & `UnifiedInputBox.swift`: added `:` prefix Go to Line matching (`:line` / `:line:col`) and caret-at-end prefill focus (`focus(prefill:)`).
- `Tests/EditorCoreTests/EditorEditingTests.swift` (new): 14 tests covering Go to Line parsing/offsets, line & block comment toggling across languages, indentation detection (spaces/tabs/mixed/empty fallback), single/multi-line indent & outdent with atomic `UndoManager` undo, auto-indent on Return (including `{|}` split), nested bracket matching, `NavigationHistory`, `editor.detectIndentation`, and Step 11 `CommandRegistry` shortcuts.

**Verification & performance**
- `scripts/test.sh --no-parallel`: **275 tests in 28 suites passed** (8.279 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app` against a scratch workspace (`sample.swift`, `two_space.js`, `tabs.go`, `styles.css`, `large.swift` 50,000 lines / 2.14 MB):
  - Go to Line via `⌘L`, `Go › Go to Line…`, and `⌘K` `:line[:col]`: jumped to exact lines/columns with `focused=true`.
  - Toggle Comment via `⌘/` and `Edit › Toggle Comment`: toggled `// ` preserving indentation in Swift and `/* … */` in CSS.
  - Indent/Outdent via `⌘]`/`⌘[` and `Edit › Indent`/`Outdent`: indented single and multi-line selections and reverted atomically with one `⌘Z`.
  - Indentation detection & auto-indent on Return: `two_space.js` detected 2 spaces (Return after `{` inserted 4 spaces; `⌘]` added 2 spaces); `tabs.go` detected tabs (Return after `{` inserted `		`; `⌘]` added `	`).
  - Previous/Next Cursor Position across files (`⌃⌘←`/`⌃⌘→` and `Go › Previous Cursor Position`/`Go › Next Cursor Position`): navigated `tabs.go` → `two_space.js` → `sample.swift` (exact line 40) → `two_space.js` → `tabs.go` with `focused=true` at every step.
  - Matching-bracket highlight: cropped capture of `sample.swift` at line `3:13` confirmed accent-tinted background on both `(` and matching `)` alongside syntax colors.
  - **50,000-line Swift file (`large.swift`, 2,145,813 chars) with line numbers + soft wrap on**: open ~49 ms (above script delays), toggle word wrap ON (`⌃⌘W`, width `1292 → 712 → 1292`) ~13 ms, Go to Line 25,000 ~39 ms, typing 20 characters at line 25,000 took **16 ms total (~0.8 ms/keystroke)**.
- Quit Pre and verified clean exit (`pgrep -x Pre` empty); removed scratch files.

**Needs human check** — See Current state (matching-bracket highlight contrast in light/dark mode; physical keyboard & IME feel on Return/Tab/Shift-Tab; Back/Forward shortcut ergonomics vs. pane history buttons).

**Note** — Uncommitted per standing rule ("commit only when the human asks"). Built-in special grammars (`.markup`, `.markdown`, `.diff`) expose `commentTokens` via `SyntaxLanguage.commentTokens` rather than adding rules to their `LanguageDefinition` JSON, keeping `SyntaxLanguageTests.everyBuiltInSurvivesJSONRoundTrip` intact.

**Next** — Begin PLAN.md step 11b (Layout persistence and file operations); see Current state.

## Editor line numbers · 2026-11-23

**Request** — Add line numbers to the code editor, optional and on by default.

**Changed** — The existing `editor.lineNumbers` setting (default on, language-scoped, Settings toggle) now drives a gutter. `Sources/EditorCore/LineIndex.swift` holds UTF-16 line starts (`\n`, `\r\n`, lone `\r`) and updates in place per edit. `Sources/Pre/LineNumberGutter.swift` adds `EditorContainer` (gutter beside the scroll view, what `TextEditorView` now hosts via `FileBuffer.editorView`) and `LineNumberGutter` (numbers the first fragment of each line on the text baseline, current line in label color, width follows digit count). `FileBuffer` updates the index in `didProcessEditing` and redraws on selection change. An `NSRulerView` was tried first and dropped (overlay/inset quirk, see the native-editor skill, text-saving-disk). This also removed the first-column clip that showed `ublic` for `public`.

**Verified** — `scripts/test.sh --no-parallel`: 261 tests passed (new `LineIndexTests`, including 500 random edits checked against a rebuild). `scripts/build-app.sh`; opened this worktree with ⌘O and FileBuffer.swift with ⌘K: numbers 1–17 aligned with their lines and line 1 highlighted. After a scroll-wheel event, line 32 showed `case inSync`, matching the file. Return inserted a line, everything below renumbered and the current line (34) was highlighted; ⌘Z restored it, and the file on disk stayed unchanged. Writing `{"editor.lineNumbers": false}` to `.pre/settings.json` hid the gutter live; deleting the file brought it back. Quit Pre and verified exit.

**Needs human check** — Gutter with word wrap on, in a popup during the zoom open, light mode, very large files (typing latency), and with a disk banner shown.

**Next** — Begin step 11 with Go to Line (the line index can back it).

## Popup opening · Editor content clipped mid-zoom · 2026-11-23

**Request** — While a file popup zooms open, the editor text stopped partway across the card.

**Cause** — `CoreAnimationCardOpener` clipped by shrinking the NSView `clipView` frame to the scaled card size, while the full-size content inside was only scaled by a layer transform. AppKit doesn't see the transform, so the text view's visible rect was cut to the small frame in unscaled points. Only the leading `scale × width` of the editor was drawn.

**Changed** — `Sources/Pre/PopupLayer.swift`: `clipView` now stays at the full resting size. The rounded clip is a `maskLayer` (position, bounds and corner radius animated), and the content's offset is part of `contentScaleView`'s transform (translation plus scale, animated through `transform.translation.*` and `transform.scale.*`). `borderLayer` moves with the card's origin. Rule: never clip AppKit content that is scaled down on the GPU with an NSView frame; use a layer mask.

**Verified** — `swift build`, `scripts/build-app.sh`. Ran `open build/Pre.app --args -PreSidebarFixture midTask -PreAnimationScale 8`, selected GitColors.swift with a CGEvent click, chose Workspace → Open as Popup, and ran `screencapture -R` 0.5 s later (`build/screenshots/popup-open-mid3.png`). Mid-zoom, the card was still overlapping the sidebar, and the editor lines ran to its right edge. Quit Pre and verified exit.

**Note** — Seen in both captures and not changed: the first column of editor text ("p" of `public`) sits under the card's left edge mid-zoom. The row's help tooltip can also show over the card.

**Needs human check** — Swipe-open a file popup at normal speed and confirm the text fills the card throughout, and that pane opening still looks right.

## Popup opening · Remove flying row title · 2026-11-23

**Request** — The popup opening animation showed a third title (besides the list row and the popup header) that moved between them; remove it.

**Changed** — Removed `PopupRowLabel` (`Sources/Pre/PopupLayer.swift`) and its overlay in `Sources/Pre/MainAreaTree.swift`. It drew a sidebar-style copy of the source row that slid from the row to the card header while fading. The card header, which fades in with the card, is now the only moving title. `Popup.hasRowSource` is still set but no longer drives any rendering.

**Verified** — `swift build` and `scripts/build-app.sh` succeeded. Not captured mid-animation (motion is a human call).

**Needs human check** — Open a file popup from the explorer list and from the sidebar (swipe and Open as Popup): only the list row and the card header title should appear.

## Step 10 · Previous menu appearance at the centered width

**Request** — Retain the centered fixed-width layout and restore the previous suggestions-menu style.

**Changes** — `CommandResultsPopover.swift` presents the native table in a nonactivating rounded menu-material panel. The selected row uses the system accent and follows keyboard or pointer movement. `UnifiedInputBox.swift` provides the field width and updates the panel anchor on geometry changes.

**Verification** — `scripts/build-app.sh` passed. In the signed midTask fixture, ⌘K and then “lexer” produced the same screen x (798) and width (480 pt) for the field and panel. Filtering reduced the panel height from 296 to 80 pt. Inspected `build/screenshots/unified-input-menu-style.png`; exercised Down/Return, mouse selection of Settings and Esc. Quit Pre and verified exit.

**Next** — Begin Step 11 with Go to Line from the focused editor.

## Step 10 · Centered fixed-width command results

**Request** — Commit Step 10 first, then center the native chooser and give it a fixed width.

**Changed** — Commit `03531b3` records the previous native suggestions implementation. The follow-up uses an `NSPopover` anchored to the title field with an `NSTableView` in `Sources/Pre/CommandResultsPopover.swift`. The field and results share 480 points of content width with a narrow-window clamp. AppKit handles the popover placement; typing, arrow keys and Return continue through the field. Esc dismisses results before returning focus.

**Verification** — `scripts/build-app.sh` built and signed Pre. In the midTask fixture opened ⌘K and filtered to “lexer”; the field center and popover center were both at screen x = 1038. The AppKit window measured 510 points wide including its frame and kept that width as it shrank from 358 to 118 points tall. Visually inspected `build/screenshots/unified-input-centered.png`. Used Down/Return and clicked a Settings result, confirming the Settings popup opened.

**Next** — Begin Step 11 with Go to Line from the focused editor.

## Step 10 · Native ⌘K suggestions

**Request** — Make the ⌘K menu native.

**Changed** — `Sources/Pre/UnifiedInputBox.swift` supplies the existing ranked matches to AppKit through `NSTextSuggestionsDelegate`. AppKit sizes and presents the suggestions, tracks selection, and handles mouse and keyboard input. The coordinator updates the active query when background file indexing finishes.

**Verified** — `scripts/build-app.sh` built and signed the app. In the midTask fixture, ⌘K opened a native suggestions window. Typed `lexer` and inspected the screen-region capture in `build/screenshots/unified-input-native.png`, showing both results below the field. Tested Down/Return and opened Settings through `/settings` using Return and a pointer click. Quit Pre and verified exit.

**Note** — The first Esc dismisses the native suggestions and keeps the query editable. A second Esc clears the field and returns focus.

**Next** — Begin step 11 with Go to Line.

## Step 10 · Unified input sheet placement follow-up

**Request** — Correct the clipped search results and inspect the running app during implementation.

**Changed** — `Sources/Pre/TitlebarDragArea.swift` anchors the input and sheet at the top of the workspace. `Sources/Pre/UnifiedInputBox.swift` lays them out in a vertical stack, with a four-point gap and a viewport sized for whole 24-point rows. The sheet spans the main area with 12-point side margins.

**Verification** — Opened `build/Pre.app --args -PreSidebarFixture midTask` with ⌘K. A cropped capture showed the input above the window and only fragments of results visible. Ran `scripts/build-app.sh`, reopened the same fixture and visually inspected `scripts/capture-window.sh build/screenshots/unified-input-layout.png 0,0,1320,265`. The field and eight complete rows were visible. Typing `lexer` produced two whole rows and the field stayed in place. Quit Pre and verified exit.

**Next** — Begin step 11 with Go to Line from the focused editor.

## Step 10 · Commands and deterministic unified input · 2026-11-23

**Request** — Implement Step 10, aim for coverage of every applicable command and prepare the structure for future AFM integration. PLAN.md records this scope and defers AFM implementation to Step 16.

**Changes** — `Sources/EditorCore/CommandRegistry.swift` defines command descriptors, string IDs and concrete argument dictionaries, keybinding validation, Git availability, path ranking and creation checks. `Sources/Pre/CommandRouting.swift`, `WorkspaceCommands.swift`, `SmartEntrySidebar.swift` and `GitWorkspace.swift` route menu/entry/Git actions. `UnifiedMatches.swift` combines enabled native menu actions with bound file, branch and Git actions, smart entries and quick open. `UnifiedInputBox.swift` presents a scrollable sheet under the title field, with Up/Down, Return, mouse selection and Esc. A window-tail responder passes original printable key events into the field editor. Global Settings → General → Command Keybindings accepts edits on Return. JSON uses e.g. `"commands.keybindings": {"unifiedInput":"cmd+shift+j"}`. Empty string unbinds; Reset restores the default.

**Verification** — `scripts/test.sh --no-parallel` passed 257 tests in 26 suites. `scripts/build-app.sh` built and signed Pre. In a temporary Git repo and reference folder: typing from Home produced the complete word; ⌘K → /stage staged MapleNotes.txt; partial paths opened the main and reference files; Return created new-step10.txt; hiding Changes then choosing the sidebar match restored it. A settings file edit updated the Go menu shortcut to J and ⇧⌘J opened the box. A conflicting override displayed both command IDs. On the final bundle, /Stage Maple selected the per-file action and git status showed the file staged, with another untracked file untouched. Mouse selection opened a reference match; Esc cleared the field and returned AX focus to the editor. Typed editor text was saved to the scratch file. Quit Pre and checked process exit.

**Needs human check** — Confirm hardware dead keys and IME composition on Home and selectable read-only patches, and VoiceOver navigation.

**Note** — Registered app commands have editable bindings. Native/dynamic menu actions retain their menu routing. Operations that need a transient view selection, such as a specific diff hunk, still belong to that view. Step 16 can use the available command IDs and target arguments for a confirmed intent preview.

**Next** — Start step 11 with Go to Line and verify both its shortcut and its unified-input route against the focused editor.

## Step 9 · In-window Settings smart-entry popup & two-column layout · 2026-11-23

**Request** — Move Settings out of a separate macOS `Settings` scene into the main window as a popup by default (`⌘,` / `Pre › Settings…`) with a sidebar smart entry, two-column searchable layout, and room for Step 16 AFM3 visual setting proposals.

**Changed** — `PLAN.md` (Native behavior checklist + Step 9) and `DESIGN.md` (§6 Main area `**Settings.**`): updated design and plan to specify Settings as a dynamic in-window smart entry opened as a popup by default. `Sources/EditorCore/SmartEntry.swift`, `WindowFolders.swift`: added `SmartEntry.Kind.settings`, `SmartEntry.settingsID`, `SmartEntry.settings(pinned:)`, and `WindowFolders.isSettingsShown` (works with or without a main folder). `Tests/EditorCoreTests/SettingsTests.swift`: added `settingsSmartEntryLifecycle` covering Home/workspace visibility, pinning, left-swipe actions, sidebar close/undo with popup restoration, and `DefaultLocation`. `Sources/Pre/PreApp.swift`, `WorkspaceCommands.swift`, `WorkspaceRegistry.swift`: replaced the SwiftUI `Settings` scene with `SettingsCommands` (`CommandGroup(replacing: .appSettings)`, `⌘,`), routing to the focused/active window or opening a Home window with Settings when zero windows are open (`requestOpenSettingsOnNextWindow` / `consumePendingOpenSettings`). `Sources/Pre/SmartEntrySidebar.swift`, `MainArea.swift`, `WorkspaceWindow.swift`, `SettingsManager.swift`: mapped `.settings` to `"gearshape"` (has `.fill` variant), rendered `SettingsView(window:store:)` in `MainArea`, added `WorkspaceWindowModel.showSettings(focusKey:scope:)`, `settingsViewState` (`SettingsViewState`), `dismissSettingsPopupIfOpen()`, `.pre/main-area.json` restore support for docked/pinned Settings, and `SettingsManager.setWorkspace`/`resetWorkspace`/`revealWorkspaceSettingsInFinder` (dismissing the Settings popup before `Open JSON` opens the file). `Sources/Pre/PopupLayer.swift`: extracted shared `CardHeaderCapsule` / `CardHeaderCapsuleStyle` / `CardHeaderCapsuleDivider` from `FileModePicker` and added `SettingsHeaderControls` (standalone `FlatToolbarButtonStyle` `curlybraces` Open JSON and `folder` Reveal in Finder buttons to the left of the `Global | Workspace` scope toggle inside `CardHeaderCapsule`) directly in `EntryCardContent`'s card title bar next to Expand/Close. `Sources/Pre/SettingsView.swift`: removed the redundant top sub-bar and refactored into an adaptive two-column searchable native SwiftUI form (`≥ 500 pt`: 178 pt left search + category sidebar + active file footer, right grouped `Form` with `ScrollViewReader`; `< 500 pt`: compact top search + segmented category picker), direct `.pre/settings.json` editing (`Overridden` pill + `Reset`), `"Global only"` disabled controls with `"Edit in Global"` link in Workspace scope, and `settingRowHighlight(key:highlightedKey:)` hook for Step 16 AFM3 visual confirmation.

**Verification** — `scripts/test.sh --no-parallel`: 251 tests in 25 suites passed (8.166 s), including `settingsSmartEntryLifecycle`. `scripts/build-app.sh` built and signed `build/Pre.app` (exit 0). Verified live in `build/Pre.app` with isolated `-PreSettingsPath /tmp/pre-step9-popup/global.json`: (1) `⌘,` inside `ws-a` kept window count at 1, added the dynamic `Settings` sidebar entry, and opened Settings as a popup (`Expand Popup to View` enabled; `build/screenshots/settings-popup.png`); (2) switching to `Workspace` scope disabled `On-Device Model` (global-only), kept `Keep .pre/ out of Git` enabled, and decrementing `Tab Width` (`4 -> 2`) in `Editor` wrote `ws-a/.pre/settings.json` (`{ "editor.tabSize" : 2 }`) while leaving `global.json` at `4` and showing `Overridden` + `Reset` (`build/screenshots/settings-popup-v2.png`); (3) typing `"tab"` into `PreSettingsSearchField` filtered down to `Tab Width` (`foundTab=1`, `foundWrap=0`); (4) `⌘Return` expanded the popup into a docked view, and `Open JSON` opened `settings.json`; (5) closing all windows (`zeroWins=0`) and triggering `Pre › Settings…` opened a new Home window (`Pre`) with the Settings popup presented (`Expand Popup to View` enabled). Quit Pre and verified exit (`pgrep -x Pre` empty); removed `/tmp/pre-step9-popup`.

**Needs human check** — Visual review of the in-window Settings popup and docked split view in light and dark mode, narrow-split collapse (`< 500 pt`), scrolling feel across categories, and physical trackpad swipe-to-minimize / expand gestures on the Settings popup.

**Note** — Removed the redundant outer `ScrollView` around macOS `Form { ... }.formStyle(.grouped)` so the grouped form fills the card edge-to-edge without nested scroll views.

**Next** — Step 10 (Command system and deterministic unified input); see Current state.

## Step 9 · Extensible layered settings · 2026-11-23

**Request** — Note in PLAN.md step 9 that settings must be designed with extensibility, clear scopes and future-proofing (referencing Zed / VS Code patterns), then proceed with step 9.

**Architecture & decisions (PLAN notes for step 10+)**
- **Schema (`SettingsRegistry`)**: Open registry in `EditorCore` (`SettingsSchema.swift`) where each `SettingDescriptor` declares a canonical dotted key, title, one-line description, extensible `SettingSection`, `SettingValueType` (`.bool`, `.int(min:max:)`, `.double(min:max:)`, `.string`, `.enumeration`, `.stringArray`, `.object`), default, `SettingScope`, `SettingAgentPolicy`, deprecation `aliases`, and optional UI placeholder. Typed `SettingKey<T>` handles give compile-time safety; future steps (step 10 keybindings, step 12 excludes, step 13 terminal retention, step 17 agent profiles) register descriptors without touching storage, layering, or UI plumbing. `exportJSONSchema()` emits a Draft 2020-12 JSON Schema with `x-pre-scope`, `x-pre-agentPolicy`, and `patternProperties` for `^(\[[^\]]+\])+$`.
- **Scopes**: `.global` (machine/app-wide only: `environment.pathOverride`, `agent.claude.binary`, `agent.codex.binary`, `intelligence.enabled`; ignored with warning if set in workspace or `[lang]`), `.workspace` (global + `.pre/settings.json`: `editor.theme`, `workspace.keepPreOutOfGit`, `agent.defaultProvider`, `agent.claude.*`, `agent.codex.*`), and `.language` (global + workspace + `[lang]` / `[c][cpp]` overrides: `editor.fontFamily`, `editor.fontSize`, `editor.tabSize`, `editor.insertSpaces`, `editor.wordWrap`, `editor.lineNumbers`).
- **Precedence & provenance**: `default` < `global` < `workspace` < `global [lang]` < `workspace [lang]` (matching VS Code and Zed so language rules like `[go]` tabs survive a workspace top-level default while workspace `[go]` always has final say). `ResolvedSetting` tracks effective value, `SettingSource`, and per-layer values.
- **File locations & JSONC**: Global at `~/Library/Application Support/Pre/settings.json` (overridable for isolated tests via `-PreSettingsPath <path>`), workspace at `<mainFolder>/.pre/settings.json`. Parsed with JSONC support (`//`, `/* */`, trailing commas, `$schema` metadata) and key-by-key fault isolation. `SettingsFile.update` preserves unknown keys, `$schema`, and `[lang]` blocks, elides defaults on global writes (while preserving explicit workspace overrides), and refuses to overwrite syntactically malformed files.
- **Reload & error reporting**: `SettingsManager` watches the global settings folder with `FolderWatcher`; `WorkspaceWindowModel` watches `.pre/settings.json` through its existing workspace `FolderWatcher`. Malformed files and invalid/out-of-scope/unknown keys surface in both the window bottom banner (`PreConfigurationProblemsBanner`, alongside language problems) and the Settings window (`PreSettingsDiagnosticsText` + malformed banner) without dropping valid keys or affecting other layers.
- **Agent access policy (`SettingsAgentBridge`)**: Agents may always read the schema and resolved settings (with provenance). They never silently write settings. `SettingsAgentBridge.checkProposal` allows proposals only for `.proposeChange` keys within valid scope/type and forbids `.readOnly` safeguard/binary keys (`environment.pathOverride`, `agent.*.binary`, `agent.claude.permissionMode`, `agent.claude.interactiveApprovals`, `agent.codex.sandbox`, `agent.codex.approvalPolicy`).

**Changed** — `PLAN.md`: expanded step 9 with extensibility, scope boundaries, JSONC/JSON Schema, and agent access requirements. `Sources/EditorCore/`: added `SettingsValue.swift` (`SettingValue`, `JSONC`, `SettingsParseError`), `SettingsSchema.swift` (`SettingScope`, `SettingAgentPolicy`, `SettingSection`, `SettingValueType`, `SettingDescriptor`, `SettingKey`, `SettingsRegistry` with 21 built-in keys and `exportJSONSchema()`), `SettingsStore.swift` (`SettingsLayer`, `ResolvedSettings`, `EditorSettings`, `SettingsFile`, `SettingsAgentBridge`); extended `ToolSpec`/`ToolResolver` in `ShellEnvironment.swift` with `executableOverride`. `Tests/EditorCoreTests/SettingsTests.swift`: 10 tests covering schema validation, custom registration/aliases, layering/language precedence, scope enforcement, fault isolation, JSONC, malformed files, non-destructive writes, JSON Schema export, and agent policy. `Sources/Pre/`: added `SettingsManager.swift` (with one-time migration from legacy `PreSyntaxTheme`/`PrePathOverride`/`PreKeepDotPreOutOfGit` UserDefaults); migrated `AppEnvironmentStore.swift`, `SyntaxPreferences.swift` (with per-window theme palettes), `WorkspaceRegistry.swift` (`activeWindow`), `FileBuffer.swift` (live font, tab width, `insertTab` spaces vs tabs, soft wrap, per-buffer palette), `WorkspaceWindow.swift` (workspace settings loading/watching, per-window `keepsDotPreOutOfGit`, live `.pre/.gitignore` sync, `configurationProblems` banner), and `SettingsView.swift` (native 4-tab SwiftUI `Settings` scene: General, Editor, Environment, Agents; read-only workspace override badges & section; Open Global/Workspace Settings).

**Verification** — `scripts/test.sh --no-parallel`: 250 tests in 25 suites passed (7.910 s), including all 10 tests in `SettingsTests`. `scripts/build-app.sh` built and signed `build/Pre.app` (exit 0). Verified live in `build/Pre.app` with isolated `-PreSettingsPath /tmp/pre-step9-verify/global.json -PreSettingsDebug YES` across two open workspace windows (`ws-a/hello.swift`, `ws-b/other.swift`): (1) incrementing Tab Width (`4 -> 6`) in Settings › Editor updated `global.json` and immediately updated both windows; (2) writing JSONC `.pre/settings.json` in `ws-a` (`"editor.tabSize": 2`, `"[swift]": {"editor.fontSize": 16}`) updated only `ws-a`, left `ws-b` at `tabSize=6 font=13.0pt`, showed `Workspace: 2` badge in Editor (`build/screenshots/settings-editor.png`) and read-only overrides in General; (3) hand-editing `global.json` (`tabSize: 8, wordWrap: true`) live-reloaded both windows without relaunching (`ws-a` kept `tabSize=2` + picked up `wrap=true`, `ws-b` got `tabSize=8 wrap=true`); (4) breaking `global.json` displayed the syntax error in Settings and both windows while `ws-a` kept working, and partial valid+invalid JSON applied valid keys (`fontSize: 15`) while reporting bad/unknown keys; (5) toggling `workspace.keepPreOutOfGit` in `ws-a/.pre/settings.json` removed and restored `.pre/.gitignore`; (6) `Open Workspace Settings` opened `ws-a/.pre/settings.json` in `ws-a` and pressing Tab inserted 2 leading spaces. Quit Pre and verified exit (`pgrep -x Pre` empty).

**Needs human check** — Visual review of all four Settings tabs (`General`, `Editor`, `Environment`, `Agents`) in light and dark mode, custom font-family fallback, and soft-wrap resizing feel in narrow splits/popups.

**Note** — Use `-PreSettingsPath <path>` when driving automated tests against `build/Pre.app` to avoid touching the user's real `~/Library/Application Support/Pre/settings.json`.

**Next** — Step 10 (Command system and deterministic unified input); see Current state.


## Sidebar · Drag-to-sort persistent entries · 2026-11-23

**Request** — Commit the sidebar pin/unpin changes (`5f7ac80`), then allow drag-to-sort for persistent sidebar items.

**Changed** — `Sources/EditorCore/SidebarPins.swift`: added `order: [SmartEntry.ID]` to `SidebarPins` (`reorderPersistent(_:before:in:)`, `restoreOrderPosition(_:at:)`, updating `pin`/`unpin`/`rename`/`remove`/`prune`/`apply(to:)`) and `SidebarReorderTarget` (`resolve(draggedID:rows:pointerY:separatorY:)`). `Sources/EditorCore/MainAreaState.swift`: persisted optional `persistentOrder` in `MainAreaStore.File` with missing-path pruning and empty-save guard update. `Tests/EditorCoreTests/SidebarPinsTests.swift`: added 3 tests (11 total) covering persistent reordering across built-in/pinned/hidden entries, undone reference order restoration, `SidebarReorderTarget.resolve` slots/gaps/boundaries/no-ops, and `MainAreaStore` round-trip/pruning of `persistentOrder`. `Sources/Pre/WorkspaceWindow.swift`, `SidebarCloseUI.swift`: added `reorderPersistent(_:before:in:)`, persisted/restored `persistentOrder`, and preserved custom order index on reference-folder swipe-remove undo. `Sources/Pre/SwipeController.swift`: added isolated `ReorderState` (`draggedID`, `indicatorLocalY`), `beginRowDrag(entry:)` / `endRowDrag()`, and `reorderTarget(...)` resolving live `rowFrames` into overlay-local Y coordinates. `Sources/Pre/SmartEntrySidebar.swift`: added `SidebarReorderOverlay` (`NSDraggingDestination` active only while dragging a persistent sidebar row so clicks/hovers/swipes/main-area drops remain untouched, plus a 2 pt accent insertion bar with a 6 pt leading ring), returned `[.move, .copy]` from `EntryDragPointer` for persistent entries so in-sidebar drags show the move cursor while main-area drops keep `.copy`, and added `Move Up` / `Move Down` context-menu equivalents on persistent rows. `DESIGN.md` §2 & Open questions: documented persistent drag-to-sort and `Move Up` / `Move Down` equivalents.

**Verification** — `scripts/test.sh --no-parallel`: 240 tests in 24 suites passed (7.532 s), including all 11 tests in `SidebarPinsTests` (`scripts/test.sh --filter SidebarPinsTests` passed in 0.003 s). Built `build/Pre.app` (`scripts/build-app.sh`, exit 0) and verified in `midTask` (`-PreSwipeDebug YES`): (1) dragging `swift build` above `Changes` drew the accent insertion indicator cleanly centered between `swift-syntax` and `Changes` (`build/screenshots/persistent-drag-sort.png`), reordered the sidebar and `Go` menu immediately (`pre, swift-syntax, swift build, Changes, Fix parser, zsh`); (2) dragging `pre` to the bottom of the persistent section moved it to the end (`reorder folder:/Users/me/pre before end`); (3) dragging persistent `Changes` onto dynamic `Tokens.swift` and dragging dynamic `Tokens.swift` onto the persistent section caused no reorder; (4) dragging persistent `Changes` into the main area `(500, 300)` opened `View: Changes` without disturbing sidebar order; (5) right-clicking `swift build` › `Move Up` moved it to the top of both the sidebar and `Go` menu. Quit Pre and verified exit (`pgrep -x Pre` empty).

**Needs human check** — Drag-to-sort feel on a physical pointer/trackpad (sorting inside the persistent section vs. dragging out to split in the main area) and insertion indicator appearance in light mode.

**Note** — Uncommitted per standing rule ("commit only when the human asks"). `5f7ac80` holds the prior pin/unpin commit. (Note: parallel `scripts/test.sh` intermittently hung on an unrelated `GitIndexCommandTests` git subprocess; `scripts/test.sh --no-parallel` and `--filter SidebarPinsTests` both completed cleanly.)

**Next** — Step 9 (Settings); see Current state.
