# Implementation handoff

## Current state

About 3 KB: what the next agent needs today. Durable findings go in `.agents/skills`, decided design in DESIGN.md, history in the log and `docs/archive/HANDOFF.md`.

- **Done** — Steps 1–16 complete (Step 16 AFM3 committed at `6f31918`, followed by Intent/Proposal layout fixes and future PLAN items 25–26). Next phase: Agents (`17` Chat smart entries & AFM adapter → `18` Claude Code → `19` Codex → `19b` Antigravity → `20` Orchestration). Repo `icui/pre` (`origin`, SSH).
- **Interface Intelligence / AFM3 (Step 16)** — `InterfaceIntelligenceProvider` (`InterfaceIntelligence.swift`, `AFM3Intelligence.swift`): `CuratedInterfaceIntelligence`, `AFM3InterfaceIntelligence` (`SystemLanguageModel.default`, greedy LRU cache, one-shot `IntentSessionWarmPool` prewarm on input focus + compact 5-field schema cutting intent latency to `1225–1505 ms`, `DynamicGenerationSchema` with `dependencies: []` and zero macros, live availability re-check), and `FixtureInterfaceIntelligence`. Surfaces: (1) curated sidebar ranking + async AFM3 smart boost (deferred while `heldSidebarOrder != nil`, reasons in tooltip/AX), (2) unified input Intent Preview (`Tab` triggers immediately / attaches to in-flight inference with `Interpreting intent…` and auto-selects or jumps to `Suggested Action`; auto-trigger on 180 ms pause configurable via global `intelligence.intentAutoTrigger`, default `true`; confirm-before-acting, bypasses `$`/`/`/`:`/bare lines, inline `PreSettingProposalBanner` in Settings for `.proposeChange`), (3) Find in Files NL search proposals (`PreFindProposalBanner`, prewarmed on open/focus via `prewarmSearchProposal` and auto-trigger gated by `intelligence.intentAutoTrigger`, with manual ✨ `Propose` always available) + bounded post-search reordering (`PreFindOrderToggle`, never reorders after user clicks a match). Model surfaces omit cleanly when off/unavailable; `find.openResultIn` stays deterministic.
- **Terminal, Tasks & Worktrees (13–15)** — Vendored SwiftTerm 1.18.0 (`Vendor/SwiftTerm`). `⌘J`/`⌃\`` terminal toggle, `⌃⇧\`` new, `$ <cmd>` command terminals, `.pre/terminal-history.json`. Tasks in `.pre/tasks.json` + global (`TasksEditorView`, Problems `⇧⌘M` -> `BuildErrorSignal`). `Worktrees` (`persistent.worktrees`) manages linked worktrees (one window per main folder via `WorkspaceRegistry`, selective `.pre/` copy, `Open Main Checkout`, `Changes` Merge/Cherry-Pick, Step 20 `WorktreeProvisioning` hook).
- **Help** — Help → Pre User Guide opens seven bundled topics, including a dedicated AFM reference, from `docs/help/`. The full-height native sidebar keeps the active topic selected on blank clicks. Update the matching topic with user-facing changes. Step 17 includes selective manual context for agents.
- **Next** — Begin PLAN step 17 (Chat smart entries and AFM adapter) with `agent-sessions`, `interface-intelligence`, and `native-editor` skills: add non-persistent chat smart entries, build the main-area chat UI (streaming messages, composer, context pills, copyable code blocks, cancel), and implement an on-device AFM3 (`FoundationModels`) chat adapter behind the agent adapter protocol.
- **Policies & Toolchain** — Never run automated prompts through `claude`/`codex` CLIs (on-device AFM3 is fine). Keep builds in `build/Pre.app`; quit Pre before `open build/Pre.app` and at task end. Numbers before pictures, cropped captures, max 3 visual rounds. Sidebar icons gray; color = state; springs bounce 0; unified 3-level `PaneSurfaces.swift`; bundle ID `dev.ccui.pre`, `"Pre Local Signing"`, target macOS 26; macOS 27.2.1, CLT, Swift 6.4.2, SDK 27.2 (no `@State`, `@Entry`, `#Preview`, SwiftPM plugins, or Metal).

**Needs human check (carried forward; details in log)**
- Step 16 (AFM3): light/dark polish of Intent Preview, Settings `PreSettingProposalBanner`, Find `PreFindProposalBanner` & `Relevance` toggle/reasons; sidebar hover deferral feel.
- Steps 10–15: light/dark unified pane surfaces & lighter inputs, Worktrees/Merge/Cherry-Pick, swipe/hover feel, slim terminal scroller, IME/dead keys, real remotes, disk sync with agents/Git.

## Log

## Help sidebar selection and appearance · 2026-11-25

- **Request** — Fix the collapsed guide after clicking empty space and style topic navigation like System Settings.
- **Changes** — In `Sources/Pre/UserGuide.swift`, ignore empty selection writes, expand the split to the available height, and use a native sidebar list with colored SF Symbol tiles.
- **Verified** — Built with `scripts/build-app.sh` and opened Help → Pre User Guide. At 680 × 380, selected AFM and ran `swift scripts/pointer.swift click 110 355` below the rows. Accessibility still showed the AFM row selected and its article visible. Switched to Folders and views, resized to 790 × 560, and clicked blank article space at 655,520. Its row and article stayed selected. Inspected a cropped sidebar capture, verified the signature with `codesign --verify --strict build/Pre.app`, and quit Pre (`pgrep -x Pre` empty).
- **Next** — Begin PLAN step 17 with the chat smart entry and AFM adapter. Verify a task setup question receives its matching bundled help topic.

## AFM help topic · 2026-11-25

- **Request** — Give all shipped AFM features a separate section in the manual.
- **Changes** — Added `docs/help/07-on-device-intelligence.md` covering model controls, intent previews, setting changes, search proposals, result ordering and sidebar ranking. The unified input topic points readers there.
- **Verified** — Ran `scripts/build-app.sh`, `diff -r docs/help build/Pre.app/Contents/Resources/Help`, and `codesign --verify --strict build/Pre.app`. Opened Help → Pre User Guide, selected the AFM topic, and read its four section headings through Accessibility. Quit Pre and verified `pgrep -x Pre` was empty.
- **Next** — Begin PLAN step 17 with the chat entry and AFM adapter. Extend the AFM topic once chat works in the app.

## Markdown user guide · 2026-11-25

- **Request** — Ship concise Markdown help for existing features, keep it current, and plan for agents to consult it.
- **Changes** — Added six topics in `docs/help/`. The build copies the Markdown to `Contents/Resources/Help` before signing. Help → Pre User Guide opens a selectable, offline reference window (`UserGuide.swift`). Added the documentation rule to AGENTS.md and selective CLI/AFM help context to PLAN step 17.
- **Verified** — Ran `scripts/build-app.sh`, `diff -r docs/help build/Pre.app/Contents/Resources/Help`, and `codesign --verify --strict build/Pre.app`. Opened the guide through the Help menu in the signed app, selected each of six topics via Accessibility, and read each article and the Swift task JSON from the window. Parsed the fenced JSON examples. Quit Pre and verified `pgrep -x Pre` was empty.
- **Note** — Topics use a level-one title, section headings, short paragraphs and occasional fenced examples. The source files are also readable directly by tools.
- **Next** — Begin PLAN step 17 at the chat entry and AFM adapter. Verify a task setup question receives the bundled task reference and an unrelated coding question receives no guide text.

## Step 16 polish · Unified input Tab intent trigger, configurable auto-trigger & AFM3 prewarm · 2026-11-25

- **Request** — Add a faster way to trigger unified-input intent guessing via `Tab`, keep auto-trigger on by default but make it configurable in Settings, and speed up on-device AFM3 intent inference.
- **Changes**
  - `Sources/EditorCore/SettingsSchema.swift`, `Sources/Pre/SettingsView.swift`: added global `intelligence.intentAutoTrigger` (`Bool`, default `true`, `.proposeChange`, titled `Auto-Predict Intent While Typing`) under `General › On-Device Intelligence`.
  - `Sources/EditorCore/InterfaceIntelligence.swift`, `Sources/EditorCore/AFM3Intelligence.swift`: added `prewarmIntentClassifier(for:)` on `InterfaceIntelligenceProvider` with a single-shot `IntentSessionWarmPool` (`LanguageModelSession.prewarm(promptPrefix:)` warmed on unified-input focus), compacted `classifyIntent` to a 5-field schema (`kind`, `targetID`, `payload`, `includeGlob`, `settingScope`) relying on `IntentPreviewValidator`'s deterministic reasons, and tightened `findInFiles` NL-echo/non-wildcard-glob validation.
  - `Sources/Pre/CommandResultsPopover.swift`, `Sources/Pre/UnifiedInputBox.swift`: added `Tab` (`insertTab:`) handling before `results.isShown` so `Tab` (1) skips the 180 ms debounce or attaches to an already in-flight classification for the same query without restarting, (2) displays an immediate `PreIntentLoadingRow` (`Interpreting intent…`) spinner row and auto-selects `PreIntentPreviewRow` upon arrival, (3) jumps straight to `PreIntentPreviewRow` when already visible, and (4) falls through to standard macOS focus navigation when empty/ineligible/unavailable (leaving `Shift+Tab` untouched). Added a discoverability hint when `intelligence.intentAutoTrigger == false` and no deterministic match exists.
  - `Sources/Pre/FindInFilesView.swift`: added `prewarmSearchProposal` on view appear and `focusRequest` (backing `proposeSearch` with its own one-shot warm pool and stable workspace-first prompt prefix), and gated automatic natural-language search proposals behind `intelligence.intentAutoTrigger` while keeping the manual ✨ `Propose` button always active.
  - `Tests/EditorCoreTests/InterfaceIntelligenceTests.swift`, `.agents/skills/interface-intelligence/SKILL.md`: added `intentAutoTriggerSettingSchema` test, updated live AFM3 benchmark to prewarm both `classifyIntent` and `proposeSearch`, and recorded prewarm/compact-schema measurements.
- **Verified**
  - `scripts/test.sh --no-parallel`: **361 tests in 40 suites passed**.
  - `PRE_LIVE_AFM3=1 scripts/test.sh --no-parallel --filter liveAFM3ScenarioBenchmark`: **10/10** scenarios accurate, `warm=true`, latency **`1225–1505 ms`** (down from `1640–2007 ms`).
  - `scripts/build-app.sh` + live AX in `build/Pre.app`:
    - `intelligence.intentAutoTrigger = false`: `"make font size 15"` showed `Press Tab to interpret with on-device intelligence.`, `Tab` immediately showed `AXBusyIndicator` + `Interpreting intent…`, then auto-selected `Set Font Size to 15` (`*SEL*`), and `Return` confirmed and dismissed the popover.
    - `intelligence.intentAutoTrigger = true`: `"settings"` kept deterministic row 1 selected after auto-trigger, and `Tab` jumped selection straight to row 5 (`Suggested action: Settings…`).
    - Quit Pre (`pgrep -x Pre` empty).
- **Needs human check** — Feel of `Tab` + `Interpreting intent…` spinner row in light/dark mode and the new `Auto-Predict Intent While Typing` toggle in Settings.
- **Note** — Uncommitted per standing rule.
- **Next** — Begin PLAN step 17 (Chat smart entries and AFM adapter) from Current state.

## Step 16 · Interface intelligence (AFM3) & roadmap update · 2026-11-25

- **Request** — Commit the lighter shared pane input box (`0b8291d`), proceed with PLAN step 16 (Interface intelligence / AFM3), add an on-device AFM adapter to Step 17, and add an Antigravity adapter after Codex (Step 19b).
- **Commit** — Committed lighter shared pane inputs at `0b8291d` (`Lighten shared pane input field background`).
- **Decisions**
  - **Zero-macro guided generation**: Used `DynamicGenerationSchema` + `GenerationSchema(root:dependencies:)` + `GeneratedContent` (macOS 26.0+) instead of `@Generable` macros, avoiding CLT SwiftPM macro plugin issues. Pass `dependencies: []` whenever child schemas are embedded inline (`GenerationSchema` rejects duplicating inline schemas in `dependencies:`).
  - **Prompt & validation safety**: Place `User input` at the end of `classifyIntent` prompts, cap candidate lists by `contextSize` (8192 vs 4096), map sidebar/search IDs to compact `"1"…"N"` slot enums, and validate every target against real commands, configured tasks, workspace files, and `SettingsRegistry` (`agentPolicy == .proposeChange` only; `.readOnly` settings always rejected).
  - **`find.openResultIn` revisit**: Kept result-click placement 100% deterministic (`automatic`: main area from Find popup, popup from docked Find view) per `DESIGN.md` ("Same action, same result" / "Clicks, drags and swipes never involve the model").
- **Changes**
  - `PLAN.md`: updated Step 17 to `17. Chat smart entries and AFM adapter`, added Step `19b. Antigravity adapter` after `19. Codex adapter`, and updated execution layer/order notes.
  - `Sources/EditorCore/InterfaceIntelligence.swift` (new), `AFM3Intelligence.swift` (new), `SmartEntry.swift`, `DynamicSidebarOrder.swift`: protocol `InterfaceIntelligenceProvider`, `CuratedSidebarRanker`, `CuratedInterfaceIntelligence`, `FixtureInterfaceIntelligence`, `AFM3InterfaceIntelligence` (actor-isolated greedy `IntelligenceDecisionCache`, live `SystemLanguageModel.default.availability` re-check, `#available(macOS 27, *)` variant display name), `IntentPreviewValidator`, `SearchProposalValidator`, `WorkspaceSearchEngine.looksLikeNaturalLanguageQuery`, and `DynamicSidebarOrder.sorted(..., preferredOrder:)` preserving `heldOrder` and past-terminal closing order.
  - `Sources/Pre/IntelligenceCoordinator.swift` (new), `SidebarCloseUI.swift`, `SmartEntrySidebar.swift`, `WorkspaceWindow.swift`: wired curated ranking + background AFM3 smart boost deferred while `heldSidebarOrder != nil`, non-persistent ranking reasons in tooltips/AX, and instant clearing when `intelligence.enabled` turns off.
  - `Sources/Pre/CommandResultsPopover.swift`, `UnifiedInputBox.swift`, `SettingsView.swift`: added Intent Preview section (`Suggested Action · Confirm to run`) below top deterministic matches without hijacking selection, `PreNoMatchNoteRow` when off/unavailable with 0 matches, live `PreIntelligenceStatusLabel` in Settings, and inline `PreSettingProposalBanner` (`Apply`/`Cancel`) inside Settings for `.settingChange` intents.
  - `Sources/Pre/FindInFilesView.swift`: added automatic natural-language search proposals + `PreFindProposeButton`, editable/runnable `PreFindProposalBanner` (`Edit` / `Use Search` / dismiss), bounded post-search `reorderSearchResults` with one-line reasons, `PreFindOrderToggle` (`Relevance` -> path order), and user-action guard so results never reorder after clicking a match.
  - `Tests/EditorCoreTests/InterfaceIntelligenceTests.swift` (new): 9 deterministic unit tests + opt-in `PRE_LIVE_AFM3=1` `liveAFM3ScenarioBenchmark`.
  - `.agents/skills/interface-intelligence/SKILL.md`: recorded `DynamicGenerationSchema` findings, prompt layout rules, and live AFM3 latency + scenario results.
- **Verified**
  - `scripts/test.sh --no-parallel`: **360 tests in 40 suites passed** (including all 9 deterministic `InterfaceIntelligenceTests`).
  - `PRE_LIVE_AFM3=1 scripts/test.sh --no-parallel --filter liveAFM3ScenarioBenchmark` on **AFM 3 Core Advanced (8192 tokens)**: sidebar boost `1314 ms` cold / `18 ms` cached; **10/10** Intent Preview scenarios accurate (`1640–2007 ms`, including rejecting `readOnly` `agents.claudePath` and ambiguous `"hello there"`); Find search proposals `1439–1773 ms` (`tasks\.json` in `Sources/**`, `swipeClose|SidebarHandler` in `Sources/**/*.swift`); Find result reordering `1628 ms` (promoted `Sources/EditorCore/Tasks.swift` first).
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app` (isolated `-PreSettingsPath /tmp/pre-step16-settings.json`):
    - **Model ON**: Settings `PreIntelligenceStatusLabel` reported `AFM 3 Core Advanced · Available (8192 tokens)`; unified input `"make font size 15"` showed `Suggested Action` (`Set Font Size to 15`) without hijacking deterministic row 0, and clicking it opened Settings to `Workspace › Editor › Font Size` with `PreSettingProposalBanner` (`13 → 15`, `Apply`/`Cancel`, captured `build/screenshots/step16_setting_proposal.png`); Find in Files `"where do we parse tasks.json"` auto-proposed `tasks\.json` in `Sources/**` (`PreFindProposalBanner`), `Use Search` streamed 58 matches in 13 files and reordered `Tasks.swift` to top with one-line reasons + `PreFindOrderToggle` (`Relevance`, captured `build/screenshots/step16_find_relevance.png`), and clicking `PreFindOrderToggle` restored path order; sidebar AX confirmed curated/boosted reasons on non-persistent rows.
    - **Model OFF (`intelligence.enabled = false`)**: Settings reported `Turned off in Settings`; Find in Files omitted `PreFindProposeButton`, `PreFindProposalBanner`, and `PreFindOrderToggle` while running plain search; Home window unified input with zero matches showed `No matching commands or files. On-device intelligence is off; use $ for Terminal or / for commands.`. Quit Pre (`pgrep -x Pre` empty).
  - Follow-up layout polish (2026-11-25): added Steps 25 (`Semantic & tool-assisted code search`) and 26 (`Local usage learning`) to `PLAN.md`; replaced multi-line attributed labels in `CommandResultsPopover.swift` with `TwoLinePopoverCellView` (separate single-line truncated title/detail labels + `backgroundStyle` selection tinting, `48 pt` intent row) to stop vertical clipping; restructured `FindInFilesView.proposalBanner` with a 3-row layout and `ProposalChipFlow` single-line rounded chips so narrow splits wrap cleanly instead of squeezing chips into tall ovals. Rebuilt `build/Pre.app` and verified both crops (`step16_intent_fixed_v2.png`, `step16_proposal_fixed_v2.png`).
- **Needs human check** — Light and dark mode appearance of the Intent Preview row, Settings `PreSettingProposalBanner`, Find in Files `PreFindProposalBanner`, and `Relevance` pill/reason subtitles; real-world feel of sidebar boost timing and hover deferral.
- **Next** — Begin PLAN step 17 (Chat smart entries and AFM adapter) using `agent-sessions`, `interface-intelligence`, and `native-editor` skills: add chat smart entries, main-area chat UI with streaming/context pills/copyable code blocks/cancel, and an on-device AFM3 chat adapter behind the agent adapter protocol.

## Softer shared pane input boxes · 2026-11-25

- **Request** — Commit the unified pane surface styling (`a4e218d`), then make the input box fill a bit lighter.
- **Changes**
  - `Sources/Pre/PaneSurfaces.swift`: added `NSColor.paneInputBackground` (`NSColor.underPageBackgroundColor` in Dark Mode, `RGB 53,53,53` vs `40,40,40` for raw `.textBackgroundColor`, staying recessed beneath `69,69,69` pane canvas and `76,76,76` cards; keeps `.textBackgroundColor` in Light Mode) and promoted `WorktreeInputField` into shared `PaneInputField` (backed by `OccludableTextField` + `paneInputSurface`).
  - `Sources/Pre/WorktreesView.swift` & `Sources/Pre/TasksEditorView.swift`: switched both views' single-line form fields to `PaneInputField` (keeping monospaced font and existing accessibility identifiers); `SettingsView.searchField` inherits `paneInputBackground` via `paneInputSurface`.
- **Verified**
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app` on `/Users/ccui/Documents/pre` (`build/screenshots/four-views-lighter-inputs-v3.png`): confirmed pixel-identical `(53,53,53)` input fill across `Configure Task` (`Label`), `Worktrees` (`Location`), and `Settings` (`Filter settings…`) against `(69,69,69)` canvas and `(76,76,76)` cards/wells, and verified typing `demo` stayed focused in `PreWorktreeBranchField` (`PreWorktreePathField=/Users/ccui/Documents/pre-demo`). Quit Pre (`pgrep -x Pre` empty).
- **Needs human check** — Lighter input box shade in dark mode and light mode across `Configure Task`, `Worktrees`, and `Settings`.
- **Note** — Uncommitted per standing rule.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) from Current state.

## Step 15 commit & unified pane surface design · 2026-11-25

- **Request** — Commit Step 15 first, then create a consistent, intuitive, readable visual design across `Configure Task`, `Build Pre`, `Worktrees` (preferring card-style form over full-width band), and `Settings`, including adding a hairline border to `Build Pre`'s command well.
- **Commit** — Committed Step 15 (Worktrees + focus/non-blocking deletion fixes) at `0e032a9` (`Step 15: Add Git worktrees entry, creation, window isolation, and removal`).
- **Design Pattern** (`Sources/Pre/PaneSurfaces.swift`) — Unified all four utility/form panes around three clear depth levels on `NSColor.entryCardBackground`:
  1. **Pane canvas**: `entryCardBackground` directly for scroll areas, toolbars, and footers, separated by hairline `Divider()`s (eliminating `.bar` strips in `TasksEditorView` and opaque dark `Form` / sidebar backdrops in `SettingsView`).
  2. **Contained card / read-only well** (`.paneCardSurface`): `.fill.quaternary` lift + `0.5 pt` `.separator.opacity(0.7)` hairline border — used for `Build Pre`'s `COMMAND` and `Environment` wells, `Worktrees`'s `CreateWorktreeForm` card and `linkedWorktreeBanner`, `TasksEditorView` variable chips, and matching `SettingsView`'s grouped `Form` section cards once `.scrollContentBackground(.hidden)` reveals `entryCardBackground`.
  3. **Editable text input** (`.paneInputSurface`): recessed `NSColor.textBackgroundColor` + `0.5 pt` `.separator.opacity(0.8)` hairline border (`1.5 pt` `.tint` when focused) — matching macOS `.textFieldStyle(.roundedBorder)` across `Configure Task`, `Worktrees`, and `Settings`.
- **Changes**
  - `Sources/Pre/PaneSurfaces.swift` (new): shared `paneCardSurface(cornerRadius:)` and `paneInputSurface(isFocused:cornerRadius:)` view modifiers.
  - `Sources/Pre/TaskViews.swift`: applied `.paneCardSurface` to `ConfiguredTaskReadyView`'s command (`8 pt`) and environment (`6 pt`) wells so they keep their calm contrast with crisp hairline borders.
  - `Sources/Pre/WorktreesView.swift`: restored card-style `CreateWorktreeForm` (`10 pt`) and `linkedWorktreeBanner` (`8 pt`) via `.paneCardSurface`, switched `WorktreeInputField` to `.paneInputSurface(isFocused:)` for high-contrast recessed editing, and unified `WorktreeRow` hover/pill fills to `.fill.quaternary`.
  - `Sources/Pre/TasksEditorView.swift`: removed mismatched `.background(.bar)` from top/bottom bars, aligned wide-mode selected task rows with `SettingsView`/`FindMatchRow` (`Color.accentColor.opacity(0.14)` + accent icon), and styled variable chips with `.paneCardSurface(cornerRadius: 5)`.
  - `Sources/Pre/SettingsView.swift`: added `.scrollContentBackground(.hidden)` to both grouped `Form` views, removed the darker sidebar column tint so wide and compact layouts share `entryCardBackground`, used `.paneInputSurface` on `searchField`, and replaced the blue compact `.pickerStyle(.segmented)` category bar with `CardHeaderCapsule` + `ToolbarTextSegment`.
- **Verified**
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app` on `/Users/ccui/Documents/pre`: opened all four views (`Configure Task`, `Build Pre`, `Worktrees` with `New Worktree` open, `Settings`) in a 2×2 grid, captured `build/screenshots/four-views-unified.png`, and confirmed all four panes now share the same canvas, elevated card/well border grammar, recessed editable inputs, and neutral capsule switchers; verified typing `demo` stayed focused in `PreWorktreeBranchField` (`focused=1`, `PreWorktreePathField=/Users/ccui/Documents/pre-demo`). Quit Pre and verified `pgrep -x Pre` empty.
- **Needs human check** — Visual check of all four views in **light mode**, wide-mode `Settings`/`Configure Task` splits, and dark-mode contrast/feel.
- **Note** — The unified surface changes (`PaneSurfaces.swift`, `TaskViews.swift`, `WorktreesView.swift`, `TasksEditorView.swift`, `SettingsView.swift`, `HANDOFF.md`) are uncommitted per standing rule.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) from Current state.

## Step 15 follow-up · Worktree form focus/styling & non-blocking deletion · 2026-11-24

- **Request** — Fix two issues in Worktrees: (1) the input boxes in Create Worktree had inconsistent colors and weren't treated as focused (typing triggered Just Type), and (2) deleting a worktree made the UI feel stuck briefly.
- **Causes**
  - `.forwardReadOnlyTyping()` was attached to `WorktreesView`'s parent `ScrollView`, and `forwardReadOnlyTyping()` (`UnifiedInputBox.swift`) intercepted `.onKeyPress` without checking if an editable `NSTextView` / `NSTextField` was first responder, stealing every typed character to the unified input box. `CreateWorktreeForm` also used `.textFieldStyle(.roundedBorder)` inside a custom card fill instead of matching `UnifiedInputBox` / `FindInFilesView`'s `.fill(.fill.quaternary)` + `.separator`/`.tint` border styling.
  - On worktree deletion, `removeWorktree` ran a full `git status --porcelain=v2 -z -uall` before showing any progress state; `WorkspaceWindow.onDisappear` didn't stop `FolderWatcher` (`FSEventStreamStop` also ran synchronously on `@MainActor`), so deleting a worktree's files could flood `@MainActor` with `diskChanged` events; `runGitAction` + `refreshRelatedRepoWindows` triggered back-to-back debounced `refreshGit()` passes with sequential per-worktree `git status -uall` calls; and `WorkspaceRegistry.window(for:)` / `WorktreeRow` ran `resolvingSymlinksInPath()` and `FileManager.fileExists` during SwiftUI renders.
- **Changes**
  - `Sources/Pre/UnifiedInputBox.swift`: `forwardReadOnlyTyping()` now returns `.ignored` when `window.firstResponder` is an editable `NSTextView` or `NSTextField`.
  - `Sources/Pre/FindInFilesView.swift`: added `onFocusChange` (`becomeFirstResponder` / `textDidEndEditing`) to `OccludableTextField`.
  - `Sources/Pre/WorktreesView.swift`: removed `.forwardReadOnlyTyping()` from the `ScrollView`; replaced `CreateWorktreeForm`'s fields with `WorktreeInputField` (`.fill(.fill.quaternary)` + `.separator` / `.tint` focus border matching `UnifiedInputBox` and `FindInFilesView`, auto-focus on open, Return submits, Esc cancels, Tab moves to Location); added `removingPaths` inline spinner & disabled state; avoided upfront `git status` on click (`git worktree remove` refuses dirty worktrees without touching disk, and cached change counts / open-window unsaved+busy checks still prompt immediately); stopped the closing worktree window's watcher before closing; optimistically removed the row on `git worktree remove` success with a single immediate `refreshRelatedRepoWindows`; removed `FileManager.fileExists` from `WorktreeRow.body`.
  - `Sources/EditorCore/DiskChanges.swift`: `FolderWatcher.stop()` sets a lock-protected stopped flag immediately (dropping in-flight events) and tears down `FSEventStream` asynchronously on its serial queue.
  - `Sources/Pre/WorkspaceWindow.swift`, `WorkspaceRegistry.swift`, `GitWorkspace.swift`: added `stopWatcher()` (called in `.onDisappear`), cached resolved folder paths in `WorkspaceRegistry` (`isOpenResolvedPath`), added `refreshStatus` on `runGitAction` and `immediate` on `refreshGit`, and parallelized per-worktree status probes with `withTaskGroup`.
- **Verified**
  - `scripts/test.sh --no-parallel`: **350 tests in 39 suites passed**.
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app`: `Workspace › New Worktree…` auto-focused `PreWorktreeBranchField`; real `CGEvent` typing (`demo`) stayed in `PreWorktreeBranchField` (`path=/tmp/pre-wt-debug/repo-demo`, no Just Type); Esc dismissed the form; captured `build/screenshots/worktree-form-fixed.png` confirming `.fill.quaternary` fields match `UnifiedInputBox`; deleting an open 400-file worktree returned `AXPress` in 9.2 ms and removed the row in 68.1 ms (max AX poll latency 58.6 ms); dirty worktree removal still showed the warning sheet (`AXDefaultButton=Cancel`) and deleted on `"Remove Anyway"`. Quit Pre (`pgrep -x Pre` empty).
- **Needs human check** — `CreateWorktreeForm` input box and focus-ring contrast in light and dark mode, and perceived responsiveness when deleting a large real-world worktree.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) from Current state.

## Step 15 · Worktrees · 2026-11-24

- **Request** — Proceed on the plan (PLAN step 15: Worktrees).
- **Decisions**
  - **Path convention**: New linked worktrees default to a sibling folder `<parent>/<repo>-<sanitized-branch>` (with `-2`, `-3`, … collision suffix) and remain user-editable via text field or `NSOpenPanel` (`Choose…`).
  - **What is copied into a new worktree**: Creating a worktree checks the source checkout's `.pre/` and offers opt-in checkboxes (default on when present) to copy only personal configuration files: `settings.json` and `tasks.json`. Window-specific state (`main-area.json`, `references.json`, `terminal-history.json`) is intentionally never copied, existing destination files are never overwritten, and `.pre/.gitignore` is prepared so `.pre/` stays out of Git when `git.keepDotPreOutOfGit` is enabled.
  - **How work comes back**: Worktrees commit on their own branch in their own isolated window (`Changes`, `Tasks`, `Terminal`, buffers); work returns to the main checkout through `Changes` branch tools — `Merge Branch` (`git merge --no-edit <branch>`), `Cherry-Pick Branch Tip`, and `Cherry-Pick Commit…` (`git cherry-pick <ref>`), with `CHERRY_PICK_HEAD` conflict detection/Abort/Continue — plus Unified Input (`Merge <branch> into <current>`) and the worktree row context menu.
  - **One window per main folder**: `WorkspaceRegistry.window(for:)` compares symlink-resolved canonical paths so Git's `/private/tmp/…` matches `/tmp/…`, focusing existing worktree/main windows without duplicates. Removing a worktree closes its open window first; dirty removals prompt with `NSAlert` (`Cancel` as default Return button, `"Remove Anyway"` runs `--force`).
  - **Step 20 isolated-agent hook**: `IsolatedWorktreeRequest` (deterministic branch `pre/agent/<slug>`, sibling directory `<parent>/<repo>-worktrees/<slug>`, `--lock --reason "Pre agent run <slug>"`) and `WorktreeProvisioning` protocol implemented on `WorkspaceWindowModel` (`provisionIsolatedWorktree` / `removeIsolatedWorktree`).
- **Changes**
  - `Sources/EditorCore/GitWorktree.swift`: `GitWorktree` model, `git worktree list --porcelain -z` / newline parsers, `defaultPath`, `add`/`remove`/`lock`/`unlock`/`prune` argument builders, dirty/locked error detectors, `GitWorktreeDotPreCopy`, `IsolatedWorktreeRequest`, and `WorktreeProvisioning`.
  - `Sources/EditorCore/GitBranch.swift`, `GitRemote.swift`, `GitCommit.swift`: `mergeArguments`, `cherryPickArguments`, `GitOperation.cherryPick` (`CHERRY_PICK_HEAD` 4th probe path, compatible with 3-path callers), and cherry-pick commit blocker.
  - `Sources/EditorCore/SmartEntry.swift`, `DynamicSidebarOrder.swift`, `Keybindings.swift`, `CommandRegistry.swift`: `.worktrees` persistent entry (`persistent.worktrees`, count badge when >1), `.changes` sidebar group & scope, `newWorktree` and `openMainCheckout` commands, `GitCommandContext.isLinkedWorktree`.
  - `Sources/Pre/WorktreesView.swift`: `WorktreeCreationState`, `WorkspaceWindowModel` worktree CRUD/open/refresh/Step 20 hooks, `WorktreesView` (header, linked-worktree banner, inline `CreateWorktreeForm`, `WorktreeRow` with monochrome icons/pills/context menu).
  - `Sources/Pre/GitWorkspace.swift`, `WorkspaceRegistry.swift`, `SmartEntrySidebar.swift`, `MainArea.swift`, `WorkspaceWindow.swift`, `CommandRouting.swift`, `UnifiedMatches.swift`: worktree polling & per-worktree change counts, Merge/Cherry-Pick menus and `Open Main Checkout` back-link in `Changes`, symlink-resolved window lookup, `square.stack.3d.up` icon & `"N worktrees"` badge accessibility text, `Workspace` menu items, and Unified Input matches.
  - `Tests/EditorCoreTests/GitWorktreeTests.swift`: 8 unit and live real-`git` E2E tests covering parsing, path collision numbering, selective `.pre/` copy, Step 20 requests, merge/cherry-pick/command availability, and full worktree lifecycle.
  - `.agents/skills/source-control/SKILL.md`: added durable Worktrees & `CHERRY_PICK_HEAD` notes.
- **Verified**
  - `scripts/test.sh --no-parallel`: **350 tests in 39 suites passed** (up from 342).
  - `scripts/build-app.sh`: assembled and signed `build/Pre.app` (`"Pre Local Signing"`).
  - Live in `build/Pre.app`:
    - Non-repo folder `/tmp/pre-wt-nonrepo`: `Go` menu showed `pre-wt-nonrepo`, `Terminal`, `Configure Task` — no `Worktrees` or `Changes`.
    - Scratch Git repo `/tmp/pre-wt-scratch/mainrepo` (with `.pre/settings.json` and `.pre/tasks.json` defining `Echo OK`): `Go` showed `Worktrees` (`Worktrees, 2 worktrees` in AX); `Workspace › New Worktree…` opened inline form, auto-filled `/tmp/pre-wt-scratch/mainrepo-feature-demo` for `feature/demo`, created worktree, copied `.pre/settings.json` + `.pre/tasks.json` (leaving `git status` clean via `.pre/.gitignore`), and opened `mainrepo-feature-demo` in its own window with `Echo OK` in `Go` and `Open Main Checkout` enabled.
    - Created `worktree-note.txt` in `mainrepo-feature-demo`, verified it appeared only in the worktree's `Changes`, staged and committed (`4701267 Add worktree note`) through `Changes`, clicked `Open Main Checkout` (`PreChangesOpenMainCheckoutButton`) and verified `mainrepo` came to front with no duplicate window.
    - Merged `feature/demo` into `main` from `mainrepo`'s `Changes` branch menu (`Merge “feature/demo” into “main”`), confirming `worktree-note.txt` and `4701267` appeared in `mainrepo`.
    - Removed clean `mainrepo-feature-demo` via `WorktreesView` (closed its window and removed cleanly with no prompt); created dirty `feature/dirty` (`dirty.txt`), clicked Remove, confirmed warning sheet appeared with `Cancel` as default button (`AXDefaultButton=Cancel`, kept worktree on Cancel), and `"Remove Anyway"` deleted it from disk and `git worktree list`.
    - Caught & fixed a `FlatToolbarButtonStyle()` 32pt width truncation on `+ New Worktree` / `Prune` (switched to `.bordered` `.controlSize(.small)`) and `"N changes"` accessibility text on `.worktrees` badge; re-captured `build/screenshots/worktrees-view-fixed.png` and verified clean layout (`114x20` button, `Worktrees, 2 worktrees`).
    - Quit Pre (`osascript`), verified `pgrep -x Pre` empty, removed `/tmp/pre-wt-*`.
- **Needs human check** — `WorktreesView`, inline `CreateWorktreeForm`, and `Changes` linked-worktree banner & Merge/Cherry-Pick menus in light/dark mode and narrow splits; keyboard/VoiceOver navigation during worktree creation and removal.
- **Note** — `FlatToolbarButtonStyle` enforces a 32pt width for icon-only toolbar buttons; text-labeled toolbar buttons should use `.buttonStyle(.bordered)` `.controlSize(.small)`. Older log entries (`Step 13 part 3` and earlier) archived to `docs/archive/HANDOFF.md`. Changes remain uncommitted per standing rule.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) using the `interface-intelligence` and `native-editor` skills: define the interface-intelligence protocol, deterministic curated ranking, AFM3 (`FoundationModels`) implementation, and fixture model in `EditorCore`, then wire sidebar smart boost, unified input intent preview (with mandatory confirmation), and Find in Files natural-language search proposals & result reordering. Verify with `scripts/test.sh --no-parallel` and live in `build/Pre.app` with the model on and off.

## Past terminals ordered by closing time · 2026-11-24

- **Request** — The past-terminal sidebar row didn't update to the terminal just closed; then: sort past terminals by closing time, not access.
- **Cause** — Archives were chosen by sidebar activity; a new `terminal-history:<UUID>` has none, so an older archive the user had viewed kept the one-row slot (and the held hover order sorted the new ID last).
- **Change** — `DynamicSidebarOrder.sorted` (`Sources/EditorCore/DynamicSidebarOrder.swift`) now picks and orders `.history` rows by their input order (newest closed first, as stored); activity only places the group (or rows in Entries mode), with each archive ranking at least as recent as older ones. `transfer(from:to:)` hands the closed terminal's activity and held row to its archive (`closeTerminal`, `Sources/Pre/TerminalsUI.swift`). Tests `pastTerminalsFollowClosingOrder`, updated `sidebarLimitsApplyToDynamicRows`.
- **Verified** — `scripts/test.sh --no-parallel`: 342 tests pass. In `build/Pre.app` on `/tmp/pre-scratch`: clicked the shown archive, then ⌃⇧\` + `exit` with the pointer over the sidebar; the row switched to the newly closed `zsh`.
- **Note** — `SidebarSource` must keep passing `terminalHistory` newest first; ordering relies on it.

## Consistent pane search fields · 2026-11-24

- **Request:** the Problems filter field had less contrast than the Find in Files query row. Make them consistent and check the other views.
- **Audit:** there were three header search styles. Find used a 13 pt secondary magnifier and 13 pt text with no fill. Problems used a caption-size icon, callout text and a `.fill.quaternary` box. Settings used caption and callout sizes in a bordered text-background box. The other main-area views (tasks editor, source control) have no header search field.
- **Changes:** a new `PaneSearchField` (`Sources/Pre/PopupLayer.swift`) copies the Find row's sizes and colours and has a tertiary clear button. Problems (`TaskViews.swift`) uses it with no box. Settings (`SettingsView.swift`) uses it but keeps its bordered box, because it sits at the top of the category column rather than in a header row.
- **Verified:** in `build/Pre.app` with the `minimal` fixture, I opened Problems with ⇧⌘M and captured the header. The field now has a 13 pt icon and 13 pt placeholder with no fill, the same as Find.
- **Needs human check:** whether the bordered box in Settings should also go.

## Stable text segment widths · 2026-11-24

- **Request:** the Problems view's All / Errors / Warnings segments changed width with the selection.
- **Cause:** `ToolbarTextSegment` (`Sources/Pre/PopupLayer.swift`) set the title to medium weight when selected and regular otherwise, so the selected label was wider.
- **Changes:** the segment now sizes itself to a hidden medium-weight copy of the title and overlays the visible label. This applies to every `ToolbarTextSegment`.
- **Verified:** `swift build` and `scripts/build-app.sh` succeed. Not checked visually.
- **Needs human check:** in Problems (⇧⌘M), switching between All, Errors and Warnings should leave every segment the same width.

## Live terminal scroller · 2026-11-24

- **Request:** commit the margin change (`6c7a3c9`), then fix the right-hand bar in terminal and task views that did nothing.
- **Cause:** SwiftTerm's standalone `NSScroller` used `.overlay` style, so its knob never faded in. The track showed, but there was nothing to drag, and it stayed disabled until there was scrollback.
- **Changes:** `Vendor/SwiftTerm/.../Mac/MacTerminalView.swift` adds `hidesScrollerUntilScrollable` (alpha 0 while `!canScroll`, width still reserved). `PreTerminalView.init` (`Sources/Pre/TerminalController.swift`) sets `scrollerStyle = .legacy` and turns that option on. The quirk is now in the process-runner skill.
- **Verified:** in `build/Pre.app`: opened this repo, New Terminal. With only a prompt, there was no bar. After `seq 300`, a knob appeared at the bottom of the track. A synthetic click on the track above the knob paged up (the last visible line went from 300 to 250) and the knob moved up.
- **Follow-up (thinner bar, cursor):** `SlimTerminalScroller` (`Sources/Pre/TerminalController.swift`) is 10 pt wide, with no slot and a 5 pt tertiary-colour knob that grows to 7 pt and darkens while hovered or dragged. Vendored patches: `scrollerClass`, plus arrow cursor rects over the visible scroller. Verified with a synthetic mouse move: the arrow showed over the knob and track (hotspot 5,5) and the I-beam over the text. A synthetic drag of the knob from y 838 to 500 scrolled to around line 167.
- **Follow-up (cutoff, right edge):** AppKit's `rect(for: .knob)` is sized for the system scroller (x −3.6, width 11 in a 10 pt view), so centring on it clipped the knob. `SlimTerminalScroller` now anchors the knob 3 pt from its right edge and clears before drawing. The terminal `FillView` right inset is 0, because the reserved scroller strip already keeps text off the border. Verified: after a hover and un-hover, the knob was about 3 pt from the card border, with no clipped or leftover pixels.
- **Follow-up (Terminal.app width):** the system overlay knob measured offscreen is 6 pt wide, 3 pt from the right edge, and about 10 pt when expanded. `SlimTerminalScroller` now reserves 14 pt and draws 6 pt, or 10 pt while hovered or dragged. Built, but not visually verified: the run used a stale Pre process (`ps` start time was before the binary), and the relaunch lost focus to Terminal.
- **Note:** before scripting keystrokes, check `ps -o lstart=` against the binary's mtime and confirm Pre is frontmost.
- **Needs human check:** knob width (6 pt, 10 pt on hover) against Terminal.app, the task run view, light-mode knob contrast, and how the hover feels.


## Terminal and task output margins · 2026-11-24

- **Request:** terminal and build/task text sat against the pane border; add a reasonable margin.
- **Changes:** `FillView` (`Sources/Pre/FileBuffer.swift`) takes optional `insets` and paints the margin as a clipped layer background (`textBackgroundColor`, refreshed on appearance change); `TerminalHostView` (`Sources/Pre/TerminalController.swift`) uses top 8, left 12, bottom 8, right 8. That covers both terminal panes and task run views. The editor's `FillView` stays at zero insets.
- **Verified:** `swift build`, `scripts/build-app.sh`; opened this repo, File > New Terminal, ran `ls -la`, captured `build/screenshots/terminal-margin2.png`: there's a 12 pt left margin, and the margin color matches the terminal background in dark mode.
- **Note:** the first version used an opaque `draw(_:)` override, and the card header (back/forward, title, close) disappeared above terminals. The layer-background version shows the header; checked with fixture `minimal`, opened folder, New Terminal, `ls`.
- **Needs human check:** a task run view, and light mode.

## Configure Task rename & defer dedicated test runner · 2026-11-24

**Request** — Keep tests as ordinary configured tasks in `.pre/tasks.json`, rename `Configure Build` to `Configure Task`, defer step 14b (Tests) out of the MVP sequence, and point Next to step 15 (Worktrees).

**Changes**
- `Sources/EditorCore/SmartEntry.swift`: renamed `SmartEntry.configureBuild` display title from `"Configure Build"` to `"Configure Task"` (keeping the persisted raw ID `"configure-build"` for `.pre/main-area.json` compatibility).
- `Sources/Pre/TasksEditorView.swift`, `Sources/Pre/TaskViews.swift`: generalized build-only UI copy (`Configure Build Tasks` → `Configure Tasks`, `Add Build Target` → `Add Task`, `Remove Selected Target` → `Remove Selected Task`, default new draft label `"Build"` → `"Task"`, `Workspace build target · .pre/tasks.json` → `Workspace task · .pre/tasks.json`).
- `Tests/EditorCoreTests/TasksTests.swift`: asserted `configureEntry.title == "Configure Task"` and updated test description.
- `DESIGN.md`, `PLAN.md`: updated configured task copy, removed the separate `Tests` persistent entry proposal, moved step 14b to low-priority **Step 24 (Dedicated test runner)** after step 23, and updated step 14's Next to Worktrees.

**Verification**
- `scripts/test.sh --no-parallel`: **341 tests in 38 suites passed**.
- `scripts/build-app.sh`: assembled and signed `build/Pre.app`.
- Live in signed `build/Pre.app` against a fresh workspace without `.pre/tasks.json` (`-PreTasksPath` isolated): sidebar and `Go` menu showed `Configure Task`; clicking `Go › Configure Task` opened `View: Configure Task` (`PreTasksEditorView`); pressing `Add Task` created a draft labeled `Task` with `Add Task` and `Remove Selected Task` controls. Quit Pre and verified exit (`pgrep -x Pre` empty).

**Note** — Raw ID `SmartEntry.configureBuildID = "configure-build"` is intentionally preserved so existing `.pre/main-area.json` layouts/pins stay compatible.

**Next** — Begin PLAN step 15 (Worktrees) from Current state.

## Dynamic sidebar visibility limits · 2026-11-24

Added Recent Files and Terminal History limits to Settings › General › Sidebar using the settings schema and existing scope-aware stepper. DynamicSidebarOrder selects members by activity and preserves held rows during interaction. SidebarCloseUI applies limits to dynamic display rows, UnifiedMatches searches the full list, and WorkspaceWindow resolves a selected file even when its group is hidden.

**Verified** — `scripts/test.sh --no-parallel` passed all 341 tests. `scripts/build-app.sh` signed the repository bundle. Opened a temporary workspace with seven recent files and three archived terminals. AX showed five and one. Pinning a file brought in the sixth. At zero, only the pinned file stayed and ⌘L opened both a hidden file and an archived terminal. Unlimited showed all seven files and three terminals. Quit Pre and checked `pgrep -x Pre`.

**Final default** — The user selected eight recent files. Ran `scripts/test.sh --no-parallel` (341 passed) and `scripts/build-app.sh`. Opened a temporary workspace with ten recent files and no settings override. Accessibility reported exactly eight dynamic file rows. Quit Pre and verified exit.

**Note** — One past terminal gives quick access to the last session. Other groups have no additional display limit. Git already supplies five recent commits.

**Next** — Resume PLAN step 14b (Tests) from Current state.

## Dynamic sidebar ordering · 2026-11-24

Fast-forwarded this worktree to local main at b1e089a, then implemented the requested three modes in DynamicSidebarOrder, WorkspaceWindow, SidebarCloseUI and General settings. Activity uses window-local event order. Diagnostic ingestion records the originating run then Problems. Archived terminals start quietly and reopening one counts as activity. Hidden and persistent rows are excluded before ranking. Settings support global defaults and workspace overrides.

**Verified** — `scripts/build-app.sh` signed `build/Pre.app`. In a temporary workspace, opened Settings and ran a global task printing `example.swift:2:1: error: sample` with exit code 1. AX reported Problems above Settings. Custom group arrows wrote the revised order to the isolated settings file. Moving the pointer over the sidebar, changing the custom order on disk, and moving out held then released the sort. `scripts/test.sh --no-parallel` passed 340 tests. Quit Pre and verified exit with `pgrep -x Pre`.

**Needs human check** — Keyboard navigation feel while new diagnostics arrive.

**Next** — Resume PLAN step 14b (Tests) from Current state.

## Step 14 follow-up bugfix · Fix crash removing task draft in TasksEditorView · 2026-11-24

**Request** — Commit the Step 14 follow-up (`4057f3e`), then fix a crash when clicking `-` on a new build config in the GUI tasks editor.

**Changes**
- `Sources/Pre/TasksEditorView.swift`: replaced array-index-based `Binding` closures and state mutators (`binding(_:_:)`, `argumentsSection`, `environmentSection`, `variablesSection`, `Run` button, and `TasksEditorState` arg/env/variable mutators) with `UUID`-keyed lookups and safe default fallbacks, and keyed the inspector `ScrollView` with `.id(draft.id)`. Previously `binding(_:_:)` did an unguarded `state.drafts[index]` read in `get`, trapping with `Index out of range` (`Pre-2026-11-24-192904.ips`) during SwiftUI's transaction flush when `deleteSelectedTask()` shrank `drafts`.

**Verification**
- `scripts/build-app.sh`: rebuilt and signed `build/Pre.app`.
- Live in signed `build/Pre.app` against a fresh workspace without `.pre/tasks.json`: opened `Configure Build`, added a target, typed in `Label`, clicked `-` (`PreTasksEditorRemoveButton`); then added two targets, added an argument and an environment variable on the second target, and clicked `-` twice back to the empty state (`ALIVE_EMPTY_STATE=true`). Quit Pre and verified exit (`pgrep -x Pre` empty).

**Next** — Continue with PLAN step 14b (Tests) from Current state.

## Step 14 follow-up · Persistent configured build targets, Configure Build GUI editor, and Step 14b (Tests) plan · 2026-11-24

**Request** — Configured build targets should by default show up as persistent entries; when there is no `tasks.json`, show a `Configure Build` entry opening a GUI `tasks.json` editor with an option to edit `tasks.json` directly; add Tests as the next step in `PLAN.md`.

**Changes**
- `Sources/EditorCore/{SmartEntry,Tasks,TaskRuns,SidebarClose,WindowFolders,CommandRegistry}.swift`: added `.tasksEditor` kind, `configureBuildID`, `task:<label>` configured build IDs/factories, `TasksLayer.fileExists`, `TaskDefinition.commandPreview`, `TasksFile.validate`/`encode`/`save` (with malformed-file overwrite protection), `TaskVariables.orderedNames`, `TaskRuns.add(id:)` for in-place reuse of `task:<label>`, `SidebarSwipeActions` (`Hide` for idle configured builds & `Configure Build`, `Stop` for running builds, immediate close for exited ad-hoc `build:N`), `WindowFolders.isTasksEditorShown`, and `EditorCommand.configureTasks` (`Configure Tasks…`).
- `Sources/Pre/TasksEditorView.swift` (new): native SwiftUI GUI `tasks.json` editor (`TasksEditorView`, `TasksEditorHeaderControls`, `TasksEditorState`) with wide two-column and compact layouts, `Workspace | Global` scope capsule, `Open JSON` and `Reveal in Finder`, malformed-file recovery banner, empty-state actions (`Add Build Target`, `Create Example tasks.json`, `Edit tasks.json Directly`), label/command/args/cwd/shell/env form with variable insertion chips, `Revert`, `Run`, and `Save`.
- `Sources/Pre/{TasksUI,TaskViews,MainArea,PopupLayer,SmartEntrySidebar,SidebarCloseUI,WorkspaceWindow,WorkspaceCommands,CommandRouting,UnifiedMatches}.swift`: emitted workspace tasks from `.pre/tasks.json` as persistent `task:<label>` sidebar entries by default (or persistent `Configure Build` when `.pre/tasks.json` is absent/empty); added `ConfiguredTaskReadyView` (command preview, cwd, execution mode, `Run`, `Edit Task…`, `Open tasks.json`), header `Run Task` / `Edit Task` controls, trailing quick Run/Stop button on configured build sidebar rows (reusing `PinButtonHitRepresentable` with hover pill & `AXButton`), in-place `task:<label>` reuse on Run/Rerun (spawning concurrent `build:N` only if already running), `Hide` vs `Close Build` handling, and `Tasks › Configure Tasks…` menu & unified input command.
- `Tests/EditorCoreTests/TasksTests.swift`: added tests for `TasksLayer.fileExists`, `TasksFile.validate`/`encode`/`save` round-trip and malformed-file protection, configured build & `Configure Build` smart entries/swipe actions, and `TaskRuns.add(id:)` reuse alongside concurrent `build:N`.
- `PLAN.md`, `DESIGN.md`: added **Step 14b. Tests** right before Step 15 (Worktrees) and documented persistent configured build targets and `Configure Build`.

**Verification**
- `scripts/test.sh --no-parallel`: **339 tests in 38 suites passed**.
- `scripts/build-app.sh`: assembled and signed `build/Pre.app`.
- Live in signed `build/Pre.app` (`-PreTasksPath "/tmp/pre build ui test/global-tasks.json"`):
  - Opened empty workspace `/tmp/pre build ui test/empty proj` (no `.pre/tasks.json`): sidebar showed persistent `Configure Build` (`Unpin Configure Build`, also listed in `Go` menu).
  - Opened `Configure Build` → verified `PreTasksEditorView`, `PreOpenTasksJSONButton`, `PreTasksScopePicker`, `PreTasksEditorOpenJSONLink`; added `Say Hi` (`echo`) via GUI and saved → `.pre/tasks.json` written, `Configure Build` disappeared, and persistent `Say Hi` appeared with trailing `Run Say Hi` button.
  - Opened `Say Hi` → verified `ConfiguredTaskReadyView` (`PreConfiguredTaskRunButton`, `PreConfiguredTaskEditButton`, `PreConfiguredTaskOpenJSONButton`, header `PreTaskRunButton` + `PreTaskEditButton`); triggered sidebar quick `Run Say Hi` → ran in place (`SAY_HI_ROWS=1`, `SUCCEEDED=true`, `PreTaskRunView`); clicked `PreTaskEditButton` → opened `TasksEditorView` popup → clicked `PreOpenTasksJSONButton` → opened `.pre/tasks.json` directly in editor.
  - Opened `/Users/ccui/Documents/pre` → verified `Build Pre` and `Test EditorCore` appear as persistent entries with trailing `Run` buttons (no `Configure Build`); inspected one window capture (`Build Pre` selected, `ConfiguredTaskReadyView` visible).
  - Quit Pre and verified exit (`pgrep -x Pre` empty); removed temp folder and capture.

**Needs human check** — Hover feel on the trailing sidebar quick Run/Stop button, trackpad left-swipe Hide/Stop on configured builds, and `TasksEditorView` + `ConfiguredTaskReadyView` polish in light and dark mode.

**Note** — Changes are uncommitted on top of `4e26095` per standing rule. Reusing `PinButtonHitRepresentable` on the trailing side of configured build rows automatically participates in `SwipeController`'s hover tracking and overflow click handling without flashing sidebar selection.

**Next** — Begin PLAN step 14b (Tests) using the `build-tasks`, `process-runner`, and `native-editor` skills: extend `.pre/tasks.json` and `TasksEditorView` for user-configured test targets (including optional single-test filter template and output parser selection: Swift Testing/XCTest, TAP, JUnit XML, or generic line-based output), build the persistent `Tests` smart entry/view (suite/case tree with pass/fail/skipped status, duration, per-test output, Run All / Rerun Failed / Run Single Test / Stop, jump to failing `file:line`), and feed failures into Problems, step 16 ranking signals, and an agent-readable snapshot. Verify with `scripts/test.sh --no-parallel` and live in `build/Pre.app` against both this repo's `scripts/test.sh --no-parallel` and a scratch project with an intentional failure.

## Build location preference · 2026-11-24

Use the signed repository bundle after building. Recorded the user’s preference in AGENTS.md. Documentation-only change. Next remains PLAN step 15.

## Problems severity segments · 2026-11-24

Requested the file-view switch appearance and one-click severity changes. TaskViews uses the shared capsule and text segments from PopupLayer. Configuration diagnostics count as errors and follow the severity and search filters.

Verified with `scripts/build-app.sh`, installed the signed bundle in ~/Applications, and opened Problems in an error-only temporary workspace. `swift scripts/ax-press.swift Warnings` produced No Matching Problems. Accessibility exposed All, Errors and Warnings as buttons and accepted a direct press on Errors. Quit Pre and verified it exited. Next remains PLAN step 15.

## Problems toolbar and installation · 2026-11-24

The user reported seeing the older view. Updated the toolbar in TaskViews.swift with a full-width filter field, compact severity menu and the shared flat toolbar button style. The earlier bundle was only in build/. Built with `scripts/build-app.sh`, copied with `ditto build/Pre.app ~/Applications/Pre.app`, and verified with `codesign --verify --strict ~/Applications/Pre.app`. Launched that installed bundle, opened a temporary malformed-task workspace and pressed ⇧⌘M. Accessibility reported Popup: Problems, Severity: All and Clear Task Problems. Quit Pre and verified it exited. Next remains PLAN step 15.

## Problems follow-up · 2026-11-24

**Request** — Surface Problems automatically and use Find-style modern rows. Updated TasksUI, TaskViews, WorkspaceWindow and the shared Find row hover state. DESIGN.md records the result-list convention.

**Verified** — `scripts/build-app.sh` signed the app. Opened a temporary workspace containing malformed `.pre/tasks.json`. Accessibility inspection showed Pin Problems and a count of one before invoking Show Problems. ⇧⌘M displayed the parsing error inside the Problems popup. Quit Pre and checked `pgrep -x Pre` returned no PID.

**Needs human check** — Hover appearance in light and dark modes. The shared sidebar accessibility description still announces a count badge as “changes.”

**Next** — Begin PLAN step 15 (Worktrees) from Current state.

## Step 14 · Tasks and running-build entries · 2026-11-24

**Request** — Proceed to the next step (PLAN step 14: Tasks and running-build entries).

**Changes**
- `Sources/EditorCore/Tasks.swift`: JSONC task file parser (`TasksFile`, stripping comments/trailing commas via existing JSONC support), schema (`{ "version": 1, "tasks": [{ "label", "command", "args", "cwd", "env", "shell" }] }`, optional `version`, direct execution by default and shell execution when `shell: true`), file locations (`<mainFolder>/.pre/tasks.json` workspace, `~/Library/Application Support/Pre/tasks.json` global), `TasksCatalog` (workspace overrides global on duplicate label; per-file fault isolation with readable `TasksLoadError`), `TaskResolver` (post-parse substitution for `${workspaceRoot}`, `${file}`, `${relativeFile}`, `${fileBasename}`, `${fileDirname}`, `${line}`, `${column}`, `${selection}`; rejects unset variables rather than substituting blanks), `TaskTrustStore` (SHA-256 fingerprint of task definition keyed by canonical workspace + label, persisted to `trusted-tasks.json`), and commented example generator.
- `Sources/EditorCore/TaskRuns.swift`: `TaskRun` (`build:N` persistent smart entries with state `.running`/`.succeeded`/`.failed(Int32)`/`.stopped`, generation counter, problem count, 64 KiB raw output cap), `OutputLinkDetector` & `IncrementalOutputScanner` (generic `path:line[:column]` detection across ANSI-stripped lines, absolute/relative/parent paths and paths with spaces, skipping URLs/timestamps), `ProblemsModel` & `TaskProblem` (window-wide deduplicated locations grouped by file/task with severity inference, `ProblemsSnapshot` for steps 17–20 agents, and `BuildErrorSignal` for step 16 curated ranking).
- `Sources/EditorCore/{SmartEntry,TerminalSessions,SidebarClose,WindowFolders,Keybindings,CommandRegistry}.swift`: added `.problems` entry kind, `.stopped` badge, `TerminalLaunch.direct(...)`, sidebar swipe `"Stop"` confirmation for running builds, `WindowFolders.isProblemsShown` / `WindowFolders.problems`, and `EditorCommand` entries `.showProblems` (`⇧⌘M`), `.editWorkspaceTasks`, `.editGlobalTasks`, `.createExampleTasks`.
- `Sources/Pre/{TasksManager,TasksUI,TaskViews}.swift`: app-wide global tasks + trust store with `-PreTasksPath` override and `FolderWatcher` live reload; workspace task loading/reloading, trust confirmation sheet showing exact resolved command/cwd/execution mode, running-build lifecycle (`runTask`, `stopTaskRun`, `rerunTaskRun`, `openProblemLocation`, `clearProblems`), `TaskRunView` (SwiftTerm + bottom problems summary bar), and `ProblemsView` (`⇧⌘M` with All/Errors/Warnings filter, search, Clear, configuration errors banner, and click-to-open).
- `Sources/Pre/{TerminalController,TerminalsUI,WorkspaceWindow,MainArea,PopupLayer,SmartEntrySidebar,SidebarCloseUI,UnsavedChangesUI,WorkspaceCommands,PreApp,CommandRouting,UnifiedMatches}.swift`: `TerminalController` PTY streaming callback, wrapped-line `path:line[:column]` link detection (single-click in build views, ⌘-click in interactive shells, hover cursor via local `.mouseMoved` monitor), hardened process-group `stop()`/`close()` (`SIGTERM`→`SIGKILL` on `-pid` and `-foreground`), `Tasks` menu, build card Stop/Rerun header buttons, sidebar context menu & busy close/quit confirmations, and unified input box task matches (`Task · Workspace` / `Task · Global`).
- `.pre/tasks.json` (git-ignored via `.pre/.gitignore`): added `Build Pre` (`scripts/build-app.sh`) and `Test EditorCore` (`scripts/test.sh --no-parallel`).
- `Tests/EditorCoreTests/TasksTests.swift`: unit tests covering JSONC parsing, fault isolation, workspace-over-global precedence, variable substitution & unset-variable rejection, direct vs shell launches, trust fingerprinting & invalidation, link detection with spaces/ANSI/wrapped lines, Problems aggregation, agent snapshot, and `BuildErrorSignal`.

**Verification**
- `scripts/test.sh --no-parallel`: **337 tests in 38 suites passed** (including all new `TasksTests`).
- `scripts/build-app.sh`: built and signed `build/Pre.app`.
- Live in signed `build/Pre.app` with `-PreTasksPath "/tmp/pre tasks step14/global-tasks.json"` and workspace `"/tmp/pre tasks step14/my project"`:
  - `Tasks` menu merged workspace + global tasks with workspace winning on `Duplicate Label`.
  - Unset `${file}` blocked launch with readable native sheet (`Couldn’t Run “Emit Problem”`).
  - With `src/Hello World.swift` open, trust sheet showed exact resolved command with spaces (`'/tmp/pre tasks step14/my project/src/Hello World.swift' '/tmp/pre tasks step14/my project'`). Running created persistent build entry, detected `src/Hello World.swift:6:5` in Problems (`⇧⌘M`) and bottom bar (inspected once in cropped capture); clicking both the Problems row and the link directly inside terminal output opened `Hello World.swift`.
  - Running a 2nd time reused cached trust (`trusted-tasks.json`, 0 sheets); editing `.pre/tasks.json` live-reloaded `Tasks` menu and re-prompted trust when `"Emit Problem"`'s definition changed.
  - `Long Job` (`trap '' TERM; sleep 47 & wait`): Stop escalated to `SIGKILL` and killed both parent shell and stubborn child (`pgrep -f "sleep 47"` empty within 2.5 s); Rerun started fresh PIDs and Stop killed them again cleanly.
  - Corrupting `.pre/tasks.json` (`{ invalid json`) surfaced the exact file/line parse error in Problems while global `Global Echo` and `Duplicate Label` remained available and ran with 0 trust sheets.
- Live on `/Users/ccui/Documents/pre` (via isolated copy + `-PreTasksPath` to avoid touching user Application Support): `Tasks` menu and unified input box listed `Build Pre` (`Task · Workspace`) and `Test EditorCore`; running `Build Pre` showed `/Users/ccui/Documents/pre/scripts/build-app.sh`, executed it to completion, and produced a freshly signed `build/Pre.app`.
- Quit Pre and verified exit (`pgrep -x Pre` empty); removed temp fixtures and capture.

**Needs human check** — Trackpad left-swipe reveal `"Stop"` on a running build, hover pointing-hand cursor over wrapped `path:line:column` links, and `TaskRunView`/`ProblemsView` spacing and contrast in light and dark mode.

**Note** — `SwiftTerm.TerminalView.mouseMoved(with:)` is `public` (not `open`), so hover link detection uses a local `.mouseMoved` monitor installed in `PreTerminalView.viewDidMoveToWindow()` and removed in `deinit`. Streaming task logs (`taskOutputLogs`) are stored off `@Published` so high-volume output does not rebuild SwiftUI per chunk. Changes are uncommitted per standing rule.

**Next** — Begin PLAN step 15 (Worktrees) using the `source-control` and `native-editor` skills: add a persistent `Worktrees` smart entry for Git repositories listing `git worktree list --porcelain`, support creating (existing or new branch, optional copy of personal `.pre/` files), opening (one window per main folder with a link back to the main checkout), and removing worktrees (confirming on uncommitted changes), plus an isolated-worktree hook for step 20 agents. Verify in a scratch repo (create on new branch, commit in new window, merge from main window, remove clean and dirty worktrees, and confirm non-repo folders show no Worktrees entry).
