# Implementation handoff

## Current state

- Installer: `scripts/install.sh` moves `build/Pre.app` to `~/Applications/Pre.app`, leaving no release bundle in `build/` after installation.

- Steps 1–19i, **20a (unread chats)** and **20b (run snapshots and review)** are complete. Step 20 is split into 20a–20e. Claude (one process per chat, `ClaudeSessionPool`), Codex (`codex app-server`) and Antigravity (`agy acp`) run as persistent processes with per-chat model/effort, approvals, expired-session recovery and steering (Claude queues).
- Permissions: `AgentPermissionLevel` (`readOnly`, `ask`, `acceptEdits`, `auto`) via `AgentPermissionManager`; standard `SKILL.md` skills (Bundled, Global, `.agents`, `.pre`); per-provider idle timeouts.
- Plan (19f–19i): JSON store (`PlanStore`) resolving workspace `plan.folder` → committed root `.pre-plan` pointer → standard committed folders (`docs/plan`, `plan`) → global `plan.folder` → `<mainCheckout>/.pre/plan/`. Committed plans follow each worktree's branch with worktree-scoped proposals (`<workspace>/.pre/plan-local/proposals/`); local `.pre/plan/` stays shared at `<mainCheckout>`. **Move Plan…** (`EditorCommand.movePlanFolder`) moves plan files both ways while keeping `.pre/plan-local/` and `.pre/chats/` local. Persistent Plan pane (`PlanView.swift`) and bundled `pre-mcp` (`Contents/Helpers/`, target `PreMCP`) share the same resolution. Design: `docs/plan-system.md`; MCP & discovery details: `agent-sessions` skill.
- Rules: provider/account calls need the human's confirm button; use `scripts/open-fixture-app.sh` for app checks; `scripts/test.sh --filter` with a timeout; agents build, test and quit only **`build/Pre Dev.app`** (`dev.ccui.pre.dev`) (including AX button and menu helpers) and never touch the human's installed Pre or run `install.sh`; commit only on request. A main-area tile is a **pane**. Repo `icui/pre`.
- Run review (20b): `RunSnapshot`/`LineDiff`/`RunReview` (`RunSnapshots.swift`); window `runStarts`/`lastRunSnapshot`, `finishRun`, `RunReviewCard` (`ChatsUI.swift`). Snapshots are in memory only (lost on quit) with limits 20,000 files, 1 MB per file, 64 MB of text; `.git`, `.pre` and gitignored paths are skipped.
- Order: **20c–20e** change review → **21** GitHub → **22** polish → **22b** retire the four parallel planning Markdown files before MVP (DESIGN.md and its history stay as linked Docs). Suggested model per message moved to post-MVP **27**.
- Minor follow-ups: Settings search skips Skills for the new folder keywords; Settings help omits the open-split counting rule; settled proposal files are never pruned.
- The repo plan lives in `docs/plan/`. Maintain it alongside the planning Markdown through 22b, following AGENTS.md.
- **Next** — Implement step 20c (Revert) from its instruction in both plans, starting from `RunReview` (each change keeps its pre-run text). Works when reverting one file and a whole run from the chat's review card restores the pre-run text, and an edit you made afterwards to the same lines asks before being overwritten.

**Needs human check**
- 20b: the **Changed N files** card's look (light mode, narrow split), and whether Open in Context should keep replacing the other pane (it opens in the focused non-chat pane; Back returns there). Expanded rows collapse when the chat pane is re-created.
- 20a: the unread dot's look beside a chat title (selected and unselected, light mode), and whether it should also show for a chat that finished while the window was in the background.
- 19i: **Choose Folder…** (`NSOpenPanel`) inside the **Move Plan…** sheet, and Settings › General › Workspace (`Plan Folder` / `Active Plan Location`) + Plan header folder badge in light mode.
- 19h: proposal card and Plan pane banner in light mode, replacement text in a narrow split, and whether on-device (AFM3) chats should get plan tools in-process (not built).
- Plan pane: trackpad drag-reorder within/across groups, narrow-pane drill-down (`< 660 pt`), light mode.
- Composer permission menu, `+` Skills section, skill pills, Settings › Agents (Permissions, Skills, Idle Timeout, effort rows).
- Live CLI checks: Claude `--plugin-dir` plan plugin; Codex `skills/extraRoots/set` + `SkillUserInput`, per-turn sandbox/approval switching, signed-out failure; Antigravity mode enforcement and restore; Allow for Session on all three; expired-session recovery; real sign-ins, Deny and permission switching.
- Antigravity picker hides nine models (incl. Default) via `PreHiddenModels.antigravity`: confirm intended.
- Settings › Sidebar › Opening from the Sidebar layout and each placement; carried-forward UI checks (chat context, split placement, model picker, AFM3 ranking, worktrees, terminal scrolling, input methods, appearance).

## Log

## Check of 20b review fixes · 2026-11-30

Human asked to check the 20b review fixes. No issues that matter found: final-newline differences now produce hunks with the missing-newline marker, and capped captures retain previously watched paths so an earlier new path does not fabricate a deletion. Reviewed the two regression tests and capture/diff call path.

Verification attempt: `CLANG_MODULE_CACHE_PATH=/tmp/pre-review-clang-cache SWIFT_MODULECACHE_PATH=/tmp/pre-review-swift-cache timeout 120 scripts/test.sh --filter RunSnapshotTests` failed during package-manifest evaluation (`sandbox-exec: sandbox_apply: Operation not permitted`); tests did not run. No product code changed, and no app or provider CLI launched. Process inspection was denied, so Pre Dev exit could not be independently verified. Current state, human checks and Next stay unchanged: 20c.

## Review fixes for 20b · 2026-11-30

The human asked whether two review comments were valid, and then to fix both. (1) Adding or removing a final newline listed the file with +0 −0 and an empty diff. `LineDiff.lines` now keeps each line's `\n`, and a last line without one shows git's `\ No newline at end of file` (`DiffLine.missingNewline`). (2) In a folder over the 20,000-file cap, a new file that sorted early pushed a watched file out of the second snapshot, so it showed as deleted. `RunSnapshot.capture` now keeps every path the previous snapshot watched and fills the remaining slots with new files. Verified: `timeout 300 scripts/test.sh --filter RunSnapshotTests` → 9 passed (new: `finalNewlineChangeShowsInTheDiff`, `cutoffKeepsWatchedFiles`); `swift build` succeeded. Not rechecked in the app.

## 20b Run snapshots and run review · 2026-11-30

- **Request** — Implement step 20b; verify a fixture run's file changes against the pre-run snapshot, including pre-existing edits and a non-repository workspace. Pre Dev quit midway (a permission grant); the human asked to finish what remained.
- **Changes** — `Sources/EditorCore/RunSnapshots.swift`: `RunSnapshot.capture(root:reusing:limits:)` walks the main folder with Find in Files' gitignore-aware walk (`WorkspaceSearchEngine.discoverWithWalk`, now internal), keeping size, date, inode and UTF-8 text (no NULs). Unchanged files reuse the previous snapshot's text. `changes(to:reported:)` returns `RunFileChange`s, where unreported paths are "observed" and identical rewrites are ignored. `LineDiff.hunks` (Swift `difference(from:)`, 3 context lines) and `DiffHunk.focusLine`. `ChatSession.reviews`, `addReview`, `markReviewed`. `ChatsUI.swift`: writable turns (`canEdit` and not Read-only) capture before the adapter stream starts, collect `fileEdited` paths, and `finishRun` compares at turn end (before a queued follow-up starts) and on Stop. `RunReviewCard` shows below the message the run ended after, with an expandable diff per file, **Open in Context** (`openRunChange` → `openProblemLocation`, recording Back) and per-run **Mark as Reviewed**. The old "Edited …" banner remains only when edits were reported but none were found on disk. `fake-claude-server.sh` `edit files`: Edit notes.txt line 3, Write docs/summary.md, Bash append to config.txt. Help: `docs/help/08-chats.md` › Review a run's changes.
- **Verified** — `timeout 300 scripts/test.sh --filter RunSnapshotTests` → 7 passed (capture, limits, non-repo created/modified/deleted diff against the pre-run text, file edited before the prompt, binary, hunks, review badge). In `build/Pre Dev.app` (`scripts/open-fixture-app.sh /tmp/pre-review-check/settings.json`, non-repo `/tmp/pre-review-check/ws` opened with `open -b dev.ccui.pre.dev <folder>`), I edited notes.txt line 1, then sent "Please edit files…". The card read "Changed 3 files": `config.txt` observed during this run (`+retries=3`), `docs/summary.md` created, `notes.txt` with only `-line 3 / +line 3 (edited by the agent)` (my line 1 edit shown as context). The sidebar showed "ready for review". After relaunch I sent "edit files again": Open in Context on config.txt put the cursor at line 2. I clicked the chat row (it opened in a split), then Open in Context on notes.txt (line 3, other pane), and ⌃⌘← returned config.txt to line 2. Read through AX and one capture. Pre Dev quit and exit verified.
- **Note** — Snapshot storage is per window in memory: `lastRunSnapshot` and each running turn's start. Only changed files' before/after text stays with the chat's reviews, which aren't archived (20e persists them). Limits (`RunSnapshotLimits.standard`): 20,000 files, 1 MB per file, 64 MB of text; over-limit or binary files are listed without a diff. Not snapshotted: Read-only turns, On-Device. Parallel writing runs each see the other's edits as observed (20e). In this shell, `osascript` keystrokes are refused; `CGEvent` keys and clicks reach Pre Dev, and AX `setValue` + `AXPress` drive the chat field and Send.
- **Next** — Step 20c (Revert), as in Current state.

## Fix migrated plan log order · 2026-11-30

- **Request** — Fix the remaining log-ordering issue from the 19i migration check (`fix it`).
- **Changes** — Assigned monotonic `createdAt` timestamps to `docs/plan/log/handoff-001.json`–`handoff-020.json` so same-day entries sort newest-first in `PlanDocument.sortLogEntries` (matching `HANDOFF.md`), and set `date: "2026-11-29"` and `createdAt: "2026-11-29T00:00:00.000Z"` on `docs/plan/log/history-023.json` and `docs/plan/log/history-030.json` (which lacked dates in `docs/archive/HANDOFF.md` and were sorting to the top of Archive). Archived `handoff-019` (`Step 19f`) in both `HANDOFF.md`/`docs/archive/HANDOFF.md` and `docs/plan/log/` to keep 20 active entries.
- **Verified** — Queried `build/Pre Dev.app/Contents/Helpers/pre-mcp --workspace /Users/ccui/Documents/pre` (`plan_list` for active and archived logs): active entries now match `HANDOFF.md` top-to-bottom, and `history-023`/`history-030` sort with `2026-11-29` entries instead of above `2026-11-30`. Confirmed `Pre Dev` is not running.
- **Next** — Resume step 20b from Current state.

## Keep DESIGN.md as a linked Doc · 2026-11-30

- **Request** — Check the 19i migration commit, then resolve its conflict with the 2026-11-29 decision to keep `DESIGN.md` as a linked repository doc (Option 1).
- **Changes** — Replaced the full-text copies in the `design` and `design-history` Doc notes with short pointers. Step 22b now retires only `PLAN.md`, `HANDOFF.md` and their two archives, keeping `DESIGN.md` and `docs/archive/DESIGN-history.md` as linked Docs (PLAN.md and `docs/plan/steps/22b.json`). Updated `AGENTS.md`, `docs/plan-system.md` and the `parallel-plans` decision to match. Plan changes went through the bundled `pre-mcp` in direct mode.
- **Verified** — Read back the step, Docs and decision through `pre-mcp` (`plan_get_step 22b`, `plan_list docs`, `plan_list decisions`) and compared them with the Markdown.
- **Note** — a0fc211 had summarized the original 19i PLAN row instead of archiving it. Restored the original row (from `git show a0fc211~1:PLAN.md`) in `docs/archive/PLAN-completed-steps.md` and step 19i, with a line on the scope change.
- **Next** — Resume step 20b from Current state.

## 19i repository plan migration · 2026-11-30

The human requested the repository migration with parallel Markdown maintenance through MVP preparation. Converted the overview, steps, current state and handoff history into `docs/plan/`, linked both design files, and updated `AGENTS.md` for dual maintenance. Step 22b reconciles and retires the four planning Markdown files before MVP sign-off. Next is 20b.

Verified in a fresh scratch clone with no workspace settings. The bundled `pre-mcp --workspace <clone>` returned the overview, next action, cleanup step, design links and archived log. In Pre Dev, Plan → Show Plan displayed `docs/plan/`, 44 steps, 2 Docs, 20 current logs, 71 archived logs and Next 20b. Quit Pre Dev and verified it exited.

## 20a pre-cutover review · 2026-11-30

The human requested a review before committing 20a. Unread state lives in memory and has no dependency on the plan format. The updated Markdown records the completed step and the remaining review work for conversion. Restored the 19i cutover as Next.

## 20a Unread chats · 2026-11-30

- Human request: "proceed with plan". 19i's repo cutover is still deferred, so started step 20, split in `PLAN.md` into 20a (unread) → 20b snapshots/run review → 20c revert → 20d disk sync → 20e transcripts and parallel runs.
- Changes: `ChatSession.isUnread` (not archived) and `apply(_:isShown:)` set unread on `turnCompleted`/`failed` (not `cancelled`) when the chat isn't shown; `ChatSessions.markRead(_:)`; `MainAreaState.shownEntries` (pane entries + popup); `SmartEntry.isUnread`. `startChatTurn` (`ChatsUI.swift`) passes `area.shownEntries`; `area` didSet (`WorkspaceWindow.swift`) clears shown chats, mutating `chats` only when one is unread. Sidebar row (`SmartEntrySidebar.swift`) draws a 7 pt accent dot after the title (white when selected), plus "Unread" in the accessibility label and tooltip. `fake-claude-server.sh` gained `later` (replies after 3 s). Help: `docs/help/08-chats.md` › Status in the sidebar.
- Verified: `timeout 300 scripts/test.sh --filter "turnEndingWhileHiddenMarksUnreadUntilShown|shownEntriesIncludePanesAndPopup"` → 2 passed. In `build/Pre Dev.app` (`scripts/open-fixture-app.sh`, scratch `build/unread-check/ws`): ⌘K, sent "later one", then ⌘L notes.txt replaced the chat pane; when the reply landed, the chat row showed the dot. Clicking the row opened the chat in a split, and the dot cleared. A reply that finishes while the chat is shown was checked only by the unit test.
- Note: the fixture settings' `"agent.defaultProvider": "claude"` didn't apply to ⌘K (the chat used On-Device), so the check ran with AFM3. Unread doesn't survive relaunch. In an earlier attempt, typed text reached the input box as a command and the window moved off-screen; click sidebar rows with `scripts/pointer.swift` after bringing Pre Dev forward.

## Pre Dev accessibility helper review fix · 2026-11-30

The human requested the review fix for the two AX helpers. Both now select Pre Dev by bundle ID, and the menu helper sends Escape to that process. With Pre Dev closed, `swift scripts/ax-menu.swift -` and `swift scripts/ax-press.swift` each printed “Pre Dev is not running.” and exited 1. Live button and menu interactions were not exercised.

## Pre Dev test build beside the installed Pre · 2026-11-30

- Human request: the human will move to writing Pre inside Pre after the 19i cutover, so agents must stop quitting "Pre" (they'd kill the app hosting their own chat). Set up one work Pre and one test Pre.
- Changes: `scripts/build-app.sh` now builds `build/Pre Dev.app` (executable/name `Pre Dev`, bundle ID `dev.ccui.pre.dev`, so its own defaults domain); `PRE_APP_VARIANT=release` builds `build/Pre.app`, used only by `scripts/install.sh` (which the human runs). New `AppSupport` (`Sources/EditorCore/AppSupport.swift`) names the Application Support folder after the bundle's `CFBundleName` (`Pre` outside an app bundle), used by global settings, tasks, task trust, skills, recovered files and syntax preferences. Pre Dev shows a "Dev" Dock badge (`UnsavedChangesUI.swift`). `open-fixture-app.sh`, `capture-window.sh`, `pointer.swift`, `scroll-sidebar.swift`, `swipe.swift` target only `Pre Dev`. Rules updated in `AGENTS.md` (Build and test: two apps, never touch `Pre`, never run `install.sh`, don't open this repo in Pre Dev, quit Pre Dev at task end), `native-editor/references/driving-and-capture.md`, `agent-sessions` skill, `docs/TEMPORARY.md`. Removed the stale `build/Pre.app`.
- Verified with the human's Pre (pid 16408) running throughout and untouched: `timeout 600 scripts/build-app.sh` built and signed `build/Pre Dev.app` (`codesign` identifier `dev.ccui.pre.dev`); `open "build/Pre Dev.app"` ran it beside Pre; System Events listed process `Pre Dev` / `dev.ccui.pre.dev`, menu bar app name `Pre Dev`, Dock `AXStatusLabel` "Dev"; `capture-window.sh` captured the Pre Dev window; `scripts/open-fixture-app.sh /tmp/pre-dev-fixture.json` reported "Pre Dev 17983 running in fixture mode"; quitting by bundle ID left only Pre 16408. `~/Library/Application Support/Pre Dev/` was created; `defaults read dev.ccui.pre.dev` is separate. No tests run (no `EditorCore` logic beyond the folder name).
- Note: Pre Dev needs its own folder-access (TCC) grants and model-visibility defaults once. HANDOFF/PLAN still describe `build/Pre.app` in older entries; that is history.

## New Chat with agent/model commands · 2026-11-30

- Human request: make "New Chat with …" available as commands for every enabled model (e.g. **New Chat with Claude Opus 5.5**), and **New Chat with Claude** without a model uses the last-used one.
- Changes: `NewChatCommand` titles (`Sources/EditorCore/AgentModels.swift`), `ChatSessions.lastChoice(for:)` (newest chat on that provider's model and effort, nil → settings), `newChat(provider:model:effort:)` (`Sources/Pre/ChatsUI.swift`), and the matches in `Sources/Pre/UnifiedMatches.swift`. CLI providers appear only when there's a main folder. On-Device Model appears only while it's available. Model commands list the picker's visible (non-hidden), non-default models. Help: `docs/help/08-chats.md`.
- Verified: `scripts/test.sh --filter NewChatCommandTests` passed (2 tests). In `build/Pre.app` (fixture mode), ⌘L with "new chat with" listed the provider and model commands. **New Chat with Claude Sonnet 5.5** opened a Claude Code chat showing Sonnet 5.5, and then **New Chat with Claude** also opened with Sonnet 5.5.

## Review fixes for 19i · 2026-11-30

Human asked whether three review comments on `119b973` were valid and asked to fix all three:
1. **Delete Plan can erase unrelated workspace files** (`PlanStore.swift`): valid (data loss). `PlanStore.deletePlan()` now removes only plan-owned files (`plan.json`, `current-state.json`, and `*.json` inside `steps/`, `docs/`, `decisions/`, `questions/`, `log/`), removing subfolders and `planDirectory` only when empty.
2. **Moving a plan pins its location across branch switches** (`PlanUI.swift`): valid. `WorkspaceWindowModel.movePlan(to:)` now clears workspace `plan.folder` when moving to a committed folder (since standard folders `docs/plan`/`plan` and `.pre-plan` already discover the plan ahead of any global default), so switching Git branches follows each branch's plan location.
3. **Moving a plan in a linked worktree hides pending proposals** (`PlanStore.swift`): valid. `PlanStore.movePlan` now moves proposal `.json` files between `<mainCheckout>/.pre/plan-local/proposals/` and `<workspace>/.pre/plan-local/proposals/` whenever the move changes proposal ownership in a linked worktree.

Verification: `timeout 240 scripts/test.sh --filter "PlanStoreTests|PlanMCPTests"` → **32/32 tests in 2 suites passed (0.462 s)** (new regression tests: `deletePlanPreservesUnrelatedFilesInSharedFolder`, `movePlanInLinkedWorktreeCarriesProposalsAcrossLocalAndCommitted`, `branchSwitchFollowsCommittedPlanLocationWithoutWorkspaceOverride`); `timeout 240 scripts/build-app.sh` rebuilt and signed `build/Pre.app`. Pre was not running.

## Check of 19i commit 119b973 · 2026-11-30

Human asked to check the last commit. `timeout 300 scripts/test.sh --filter "PlanStoreTests|PlanMCPTests"` passed 29/29. One issue found by reading the code, not fixed: `PlanStore.deletePlan` removes the whole `planDirectory`, and **Move Plan…** (or `plan.folder`) accepts any existing folder that has no plan entry names in it. If you move the plan into `docs/`, then Plan › Delete Plan… deletes all of `docs/`. Minor: editing **Plan Folder** in Settings while a plan exists makes the plan pane show the empty state (the plan is still on disk). Pre was not running.

## Step 19i (part 1): plan folder setting & discovery · 2026-11-30

- **Milestone / Request** — Moved `19e` (Suggested model per message) to post-MVP step **27** in `PLAN.md`, then implemented PLAN step **19i (Plan folder setting)** while leaving the one-time cutover of this repo's `PLAN.md`/`HANDOFF.md` for later (`proceed, then start 19i but leave the one-time cutover for now`).
- **Discovery, Git & worktree behavior** —
  - `PlanLocation.resolve` precedence (shared by `Pre` and `pre-mcp`): explicit workspace `plan.folder` in `.pre/settings.json` → committed root `.pre-plan` pointer file (`{"schemaVersion": 1, "folder": "..."}`, created only for custom committed folders and removed when moving to a standard folder or back to `.pre/plan`) → standard committed folders (`docs/plan`, `plan`) when `<workspace>/<folder>/plan.json` exists → optional global `plan.folder` default → `<mainCheckout>/.pre/plan/`.
  - `pre-mcp` reads the same discovery chain (and also accepts `--plan-folder <path>` as an explicit override), so fresh clones discover committed plans without gitignored `.pre/settings.json`.
  - Local `.pre/...` plans stay shared at `<mainCheckout>/.pre/plan/` with proposals in `<mainCheckout>/.pre/plan-local/proposals/`. Committed plans resolve per worktree (`<workspace>/<folder>/`) so they follow each branch and store proposals in `<workspace>/.pre/plan-local/proposals/` so branch proposals don't leak across worktrees.
  - Git merges: one-file-per-item JSON (sorted keys, pretty-printed with trailing newlines) lets independent steps, decisions, questions, docs and log entries merge cleanly across branches without single-file conflicts.
- **Changes** —
  - `PLAN.md`: moved `19e` to `27. Suggested model per message (future)`, added `19h` to Done, updated `19i` Next step to `20`.
  - `EditorCore`: `PlanOperations.swift` (new `PlanStoreError` cases), `PlanStore.swift` (`PlanPointer`, `ResolvedPlanLocation`, `PlanMoveResult`, `PlanLocation.resolve`/`resolveTarget`/`proposalsDirectory`/`affectsDiscovery`, `PlanStore.open`, `PlanStore.movePlan` with atomic rollback & `.pre-plan` sync), `PlanProposals.swift` (worktree-scoped `proposalsDirectory`), `PlanMCPServer.swift` (`--plan-folder` / `planFolder` config + `PlanStore.open`), `SettingsSchema.swift` (`SettingKey.planFolder` under Workspace), `CommandRegistry.swift` & `PlanPaneState.swift` (`EditorCommand.movePlanFolder`).
  - `Pre`: `WorkspaceWindow.swift` (`planLocation`, settings reload & FSEvents discovery refresh), `PlanUI.swift` (`syncPlanStoreLocation`, `promptMovePlanFolder`, `chooseMovePlanDestinationFolder`, `movePlan(to:)`, `PlanCommands`), `CommandRouting.swift` (`.movePlanFolder`), `PlanView.swift` (clickable folder badge, overflow `Move Plan…`, committed-folder empty-state note), `SettingsView.swift` (`Plan Folder`, `Active Plan Location`, `Move Plan…` in Settings › General › Workspace).
  - Tests & docs: `Tests/EditorCoreTests/PlanStoreTests.swift`, `Tests/EditorCoreTests/PlanMCPTests.swift`, `docs/help/09-plan.md`, `docs/help/06-settings.md`, `.agents/skills/agent-sessions/SKILL.md`.
- **Verified** —
  - `timeout 240 scripts/test.sh --filter "PlanStoreTests|PlanMCPTests|PlanPaneTests|SettingsTests|CommandRegistryTests"` → **61/61 tests in 6 suites passed (0.475 s)** (folder validation, resolution precedence, `.pre-plan` pointer sync, moving both ways while keeping `.pre/plan-local/` local, worktree branch-following + worktree-scoped proposals, fresh-clone discovery in both `PlanLocation.resolve` and `PlanMCPServer`).
  - `timeout 240 scripts/build-app.sh` built and signed `build/Pre.app` + `Contents/Helpers/pre-mcp`.
  - Bundled-app + `pre-mcp` check in `build/Pre.app` (`scripts/open-fixture-app.sh`) on scratch Git repo `/tmp/pre-19i-test/repo`: created plan + step 1 in `.pre/plan/`, ran `Plan › Move Plan…` → `docs/plan` (moved `plan.json`, `current-state.json`, `steps/1.json`, removed `.pre/plan/`, wrote `.pre/settings.json`, no `.pre-plan`), committed `docs/plan/`, cloned to `/tmp/pre-19i-test/clone` (no `.pre/`), confirmed bundled `Contents/Helpers/pre-mcp --workspace /tmp/pre-19i-test/clone` returned `Goal: Ship committed plan` + step 1, opened the clone in `build/Pre.app` and visually confirmed the Plan header (`docs/plan/`) and Settings › General › Workspace (`docs/plan/ (committed · discovered)` + `Move Plan…`), then pressed `Move Plan…` → `.pre/plan` to move the plan back to local storage. Quit Pre (`! pgrep -x Pre`) and removed scratch files.
- **Note** — This repo's one-time cutover (`PLAN.md`/`HANDOFF.md` → committed `docs/plan/`, updating `CLAUDE.md`, removing old Markdown files) was intentionally deferred per human instruction.
- **Needs human check** — `Choose Folder…` (`NSOpenPanel`) inside the `Move Plan…` sheet; Settings › General › Workspace and Plan header folder badge in light mode.
- **Next** — Either run the deferred 19i one-time repo cutover when requested, or start step **20 (Change review)** as written in Current state.

## Check of 19h review fixes · 2026-11-30

Human asked to check commit 3d27be3. `timeout 120 scripts/test.sh --filter PlanMCPTests` passed all 17 tests, including the original wrong-step case. A temporary EditorCore reproduction confirmed that rejecting a colliding add also blocks an independent status change to an existing step. In PlanProposalsView the three-line limit applies even when Show More is hidden. An AppKit measurement of a 203-character paragraph at 250 pt gave five lines. The narrow-pane case was checked by measurement and code inspection. Pre exited. Next remains 19i.


## Proposal rows show the text being written · 2026-11-30

Human: "commit, then check these 2 comments" (review fixes committed as 8acb3e8), then "yes" to showing replacement text.

- Comment 1 (rejecting the agent's add, then accepting its status change marks the person's own step done): already fixed by 8acb3e8; the reviewer read the code before it. New test `rejectingAnAddWhoseIDWasTakenKeepsLaterOperationsOffThePersonsStep` runs their exact sequence: Accept refuses, and the step stays To Do.
- Comment 2 (cards hide replacement text): `PlanOperation.proposalDetail` (`PlanMCPOperations.swift`) lists "Field: value" for every field an operation sets. Edits that empty a field show `(empty)`; add defaults are omitted. `ProposalDetailText` in `PlanProposalsView.swift` shows it under each row, three lines with Show More/Show Less, selectable. Help: `docs/help/09-plan.md`.
- `@State` doesn't build with the Command Line Tools (no SwiftUI macro plugin). Recorded in the native-editor skill; use an `ObservableObject` + `@StateObject`.

Verification: `timeout 400 scripts/test.sh --filter PlanMCPTests` → 17 passed (`proposalRowsShowTheTextBeingWritten`, plus the comment-1 test). In `build/Pre.app` (fixture mode, `/tmp/pre-19h-ws`), a proposal written with `pre-mcp --mode propose` showed in the Plan pane banner with the instruction cut to three lines. Show More revealed the completion check and "Notes: (empty)". Pre quit afterwards.

## Review fixes for 19h · 2026-11-30

Human asked whether four review comments were valid. Results:
1. Antigravity auto-allow matched any `mcp_pre_*` name, so a user's server named `pre_…` could run in Read-only. Valid (safety). Fixed: `PlanMCPServer.toolNames` exact match in `AntigravityChatAdapter.swift`.
2. `updateStep` with `status` (or any field meant for another op) was dropped silently, and no-ops were "Accepted". Valid (reproduced with `pre-mcp`). Fixed: `PlanMCPOperation.decode` rejects keys the op didn't read; `PlanProposal.make` rejects operations that change nothing.
3. An ID that a proposal would create, taken meanwhile by a manual add, let later operations link to the person's item. Valid (reproduced). Fixed without new state: `isOutOfDate` treats an unaccepted add whose ID now exists as out of date, for it and every later operation (`PlanOperation.createdKey`).
4. Rows don't show the replacement text. True, but below the bug bar (the result is what was proposed, and ⌘Z undoes it). Left open in Current state.

Verification: `timeout 400 scripts/test.sh --filter "PlanMCPTests|AntigravityChatAdapterTests"` → 25 tests passed (new: fields for another op and no-ops refused, taken ID → out of date, exact-name auto-allow). `scripts/build-app.sh` rebuilt.

## Review of MCP commits f76a8ad and 85fb9e1 · 2026-11-30

Human requested a review of the last two commits. In a temporary EditorCore workspace, proposed adding step 1 and marking it done, manually added a different step, rejected the proposed add and accepted the status update. The manual step became done. Also traced the review card: updateStep omits its replacement fields from the only per-operation preview. `timeout 120 scripts/test.sh --filter PlanMCPTests` passed all 12 tests. No app or provider was launched. Product code was untouched.

## Live plan-edit checks for 19h · 2026-11-30

Human: "let claude, codex and antigravity perform real plan edit tests, but keep the edits uncommited and ask me for approval before sending any conversation".

- Setup: scratch Git repo `/tmp/pre-live-plan` with a two-step plan in `.pre/plan/` (gitignored, so edits stay uncommitted). Logging wrappers `/tmp/pre-live-bin/<cli>-tee.sh`, settings `/tmp/pre-live-logs/settings-<provider>.json` (Read-only, wrapper binary). Pre launched with `-PreSettingsPath` (not fixture mode). Message: "Use the pre plan tools only. Read the plan summary, then propose marking step 1 as started and adding an open question 'Which language should the second greeting use?' linked to step 2. Don't edit any files."
- Approvals: round 1 Antigravity; round 2 Codex; round 3 (after "proceed") Antigravity retry and Claude; round 4 Claude retry. Each run was approved with a confirm button first.
- Antigravity (one turn): `pre` loaded and `mcp_pre_plan_summary` was called, but agy asked permission (`kind: "other"`) and Pre's Read-only auto-denied it, so nothing was proposed. Fix: `AntigravityChatAdapter.swift` allows `mcp_pre_*` permission requests when the chat launched `pre-mcp`. Fixture `antigravity-live-mcp-permission.jsonl` and test `PlanMCPTests.antigravityRunsPreToolsWithoutAskingEvenInReadOnly`. Retry: Pre allowed four `mcp_pre_*` requests, Antigravity proposed step 2 started plus question q-2 linked to step 1, and **Accept All** applied both as `agent:antigravity`.
- Codex (one turn): per-thread `config` started `pre`. It called `plan_summary` and `plan_submit` with no approval prompt and proposed exactly the two operations. **Accept All** in the chat made `steps/1.json` `started` and added `questions/q-1.json` (linked to step 2), both `updatedBy: agent:codex`. `git status` in the scratch repo stayed clean. Recording: `codex-appserver-live-mcp.jsonl`.
- Claude (two turns, plan mode): `pre` connected and the read tools ran with no prompt, but on the first turn the model declined `plan_submit` ("a proposal counts as a change"). `PlanMCPServer.swift` (`plan_submit` description and propose-mode instructions) and the `plan` skill now say a proposal changes nothing and is meant for read-only and plan modes. On the retry Claude called `plan_submit` with no prompt and proposed decision `dec-1` linked to step 2. Accept applied it as `agent:claude`. Recording: `claude-live-mcp-propose.jsonl` (redacted).
- Result in `/tmp/pre-live-plan`: steps 1 and 2 started, questions q-1/q-2, decision dec-1, all agent-stamped; `git status` clean (plan in ignored `.pre/`). Logs in `/tmp/pre-live-logs/`.
- Verification: `timeout 400 scripts/test.sh --filter "PlanMCPTests|AntigravityChatAdapterTests"` → 22 tests passed; `scripts/build-app.sh` rebuilt. Pre quit afterwards.

## Step 19h: agent plan access and proposals · 2026-11-30

Human: "proceed with plan" (Next was 19h).

- `pre-mcp` (`Sources/PreMCP/main.swift`, `Package.swift` product `pre-mcp`) serves `PlanMCPServer`: read tools `plan_summary`, `plan_get_step`, `plan_get_current_state`, `plan_list`, and `plan_submit` with flat typed ops (`PlanMCPOperation`, no deletes). Propose mode saves a `PlanProposal` (dry-run validated, add IDs frozen, base `updatedAt` stamps) in `.pre/plan-local/proposals/`; direct mode applies all ops at once as `agent:<name>`.
- `ChatTurnRequest.planServer` (`PlanMCPLaunch`) wires it into Claude (`--mcp-config`, `--allowedTools mcp__pre`), Codex (thread `config` dotted `mcp_servers.pre.*`) and Antigravity (`mcpServers`). Pre sets it for every CLI chat (`ChatsUI.swift` `planServer(for:)`).
- UI: `PlanProposalsView.swift` card (per-op Accept/Reject, Accept All/Reject All, Out of date) in the chat transcript and above the Plan pane's section bar while pending; `PlanUI.swift` proposal watcher and accept/reject (accept is one ⌘Z step). Quiet **Propose Marking Step N Done…** link after a step-linked chat's turn (`stepToProposeDone`/`proposeStepDone`). Draft with Agent now creates the plan first so proposals have something to target.
- Bundled `plan` skill (`docs/skills/plan/SKILL.md`) rewritten to use the MCP tools. `scripts/build-app.sh` bundles and signs `Contents/Helpers/pre-mcp`. `fake-claude-server.sh` proposes through `pre-mcp` on `plan_submit` messages. Help: `docs/help/09-plan.md` (Changes proposed by agents, Agents outside Pre), `docs/help/08-chats.md`. Skill: agent-sessions "Plan MCP server". PLAN row moved to `docs/archive/PLAN-completed-steps.md`.

Verification:
- `timeout 400 scripts/test.sh --filter "PlanMCPTests|ClaudeChatAdapterTests|CodexChatAdapterTests|AntigravityChatAdapterTests|ClaudeSessionPoolTests"` → 70 tests in 5 suites passed (new `PlanMCPTests`: protocol, read tools, propose vs. direct, refused ops save nothing, accept/reject, out of date, args, Claude/Codex/Antigravity wiring).
- `build/Pre.app` via `scripts/open-fixture-app.sh /tmp/pre-19h-settings.json` (fake-claude-server) on scratch `/tmp/pre-19h-ws`: Start Step in Chat sent the scoped prompt; `ps` showed `--mcp-config …pre-mcp… --mode propose --chat chat:1 --agent claude --allowedTools mcp__pre`; the quiet link appeared and the fake agent proposed done + log entry; the card showed in the chat; Accept made `steps/1.json` `done` / `agent:claude`, Reject left no `log/` folder. A direct `pre-mcp --agent external` call added step 2 (`agent:external`) and the open Plan pane showed it at once. Pre quit afterwards.

Note: settled proposal files stay in `.pre/plan-local/proposals/` (no pruning yet). Codex/Antigravity wiring is covered by tests only.

## Plan pane Archive layout & capsule section bar · 2026-11-30

- **Milestone / Request** — Fix the large top gap when the Plan Archive section is empty and match the Plan section switcher to the app's capsule segment UI (`the archive section has a huge gap. also make the segmanets look more like other segment ui in the app`).
- **Changes** —
  - `Sources/Pre/PlanView.swift`: pinned `activePlanView` top-aligned with `.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)` and expanded `sectionBody(plan)` plus the empty `ContentUnavailableView`s in `PlanArchiveSection` and `PlanStepsWorkspace.stepDetailContainer` to `.frame(maxWidth: .infinity, maxHeight: .infinity)` so an empty Archive no longer vertically centers the whole Plan header + bar down the pane; replaced the `.pickerStyle(.segmented)` section bar in `PlanView.sectionBar` with the shared `CardHeaderCapsule` + `ToolbarTextSegment` inside a horizontal `ScrollView` (matching Settings, Problems, Tasks, and Worktrees).
- **Verified** —
  - `timeout 240 scripts/build-app.sh` built and signed `build/Pre.app`.
  - Verified live in `build/Pre.app` (`scripts/open-fixture-app.sh`) on a scratch workspace with 1 step and an empty archive: `PlanSectionPicker` frame stayed at `255,167,315,28` (`0 pt` shift) switching between Steps and Archive, and inspected one cropped screenshot confirming the top-pinned header, capsule segment bar, and centered `Archive Is Empty` body. Quit Pre and confirmed `! pgrep -x Pre`.
- **Needs human check** — Light-mode visual check of the Plan section capsule bar and narrow-pane horizontal scroll.
- **Next** — Start step **19h (Agent plan access and proposals)** as written in Current state.

## Installer moves the release bundle · 2026-11-30

Human requested no duplicate release app after installation. Changed `scripts/install.sh` from `cp -R` to `mv`. Verification: `bash -n scripts/install.sh` passed. Installer was not run. Note: the next install removes the build copy by moving it; Pre Dev remains a separate app. Next remains step 20c as above.
