# Implementation handoff

## Current state

- Steps 1–19d, **19c**, **19f**, and **19g** are complete. Claude (`ClaudeSessionPool`), Codex (`codex app-server`), and Antigravity (`agy acp`) run as persistent processes (one per provider per window on `AgentConnection.swift`, or one per chat for Claude) with per-chat model/effort pickers, Settings defaults, Allow / Allow for Session / Deny approvals, expired-session recovery, and steering (Codex & Antigravity; Claude queues).
- **Unified Permission Manager + pure standard `SKILL.md` skills** (2026-11-29): `AgentPermissionLevel` (`readOnly`, `ask`, `acceptEdits`, `auto`) and `AgentPermissionManager` (`AgentPermissions.swift`), `agent.permissionLevel` (default `"ask"`), composer permission menu, `+` picker Skills section, `ChatSkillPill` pills, and **Settings › Agents › Skills** (`Bundled`, `Global`, `.agents`, `.pre`; `.pre/skills` overrides `.agents/skills`). Configurable per-provider idle timeout: `agent.{claude,codex,antigravity}.idleTimeoutMinutes` (defaults: Claude 15 min, Codex/Antigravity Off).
- **Structured JSON plan store (19f) + Plan pane (19g)** (2026-11-29): `PlanModels.swift`, `PlanOperations.swift`, `PlanStore.swift`, and `PlanPaneState.swift` in `EditorCore`; `PlanUI.swift` and `PlanView.swift` in `Pre`. Default folder is `<mainCheckout>/.pre/plan/` (worktrees resolve to main checkout); local-only state lives outside (`.pre/chats/<n>.json`, `.pre/plan-local/`). The `Plan` sidebar entry is persistent whenever a workspace is open (empty state offers **New Plan** and **Draft with Agent**). All five sections (**Steps** grouped Now/Next/Later/Done, **Docs**, **Decisions** + Open Questions, **Log** + Current State, **Archive**) edit in place with atomic drag-reorder, `⌘Z`/`⇧⌘Z` undo/redo, and 20 `CommandRegistry` commands in the **Plan** menu and `⌘L`. Help topics updated (`docs/help/08-chats.md`, `docs/help/09-plan.md`).
- All provider/account calls, including login-status probes, need the human’s confirm button per AGENTS.md. Use fixture executables via `scripts/open-fixture-app.sh` for automated checks. Run `scripts/test.sh` with a timeout and filter. Test the bundle in `build/Pre.app` and quit it afterwards. Commit only on request.
- Order (2026-11-29): **19h** agent plan access and proposals (`pre-mcp`) → **19i** Plan folder setting (and one-time conversion of this repo's `PLAN.md`/`HANDOFF.md` outside the app) → **19e** suggested model per message → **20** change review. Design in `docs/plan-system.md`. Repo is `icui/pre` (origin, SSH).
- Terminology (2026-11-29): a main-area tile is a **pane** (popups float, splits divide). `.pre/main-area.json` uses pane key names (`focusedPane`, `nextPaneID`, `pane`). Reserve "view" for SwiftUI/AppKit views, the View menu and file view modes.
- Minor follow-ups noted in earlier reviews: Settings search skips Skills for the new folder keywords (review of 45306d6); Settings help omits the open-split counting rule (recheck of d1b84ad/538505b).
- **Next** — Start PLAN step **19h (Agent plan access and proposals)**: read the 19h row in `PLAN.md` and `docs/plan-system.md`, add the bundled stdio MCP server target (`pre-mcp`) exposing typed read and propose/apply plan tools, wire `pre-mcp` into Claude (`--mcp-config`), Codex (`-c mcp_servers`), and Antigravity (`mcpServers`) in propose mode (plus direct in-process `EditorCore` calls for on-device AFM3 and direct-mode `pre-mcp` for external agents), surface per-operation proposals with accept/reject and out-of-date detection in both the chat view and Plan pane, update the bundled `plan` skill to use `pre-mcp`, and add the quiet post-turn step-completion proposal action on step-linked chats. It works when `scripts/test.sh` covers MCP propose/direct modes, provider MCP launch wiring, accept/reject and out-of-date proposals with a fixture agent calling `pre-mcp`, and in `build/Pre.app` Starting a step in Chat lets a fixture run propose done + log entry, accepting one and rejecting the other, while an external direct-mode `pre-mcp` call applies immediately and reloads in the Plan pane.

**Needs human check**
- Plan pane (19g): trackpad drag-to-reorder steps within and across groups (`Now`/`Next`/`Later`/`Done`), narrow-pane / popup drill-down transition (`< 660 pt`), and light-mode visual polish.
- Visual layout & interaction of the composer permission menu, `+` picker Skills section, `ChatSkillPill` pills, and **Settings › Agents** (**Permissions**, **Skills**, Idle Timeout steppers, and Antigravity / Codex reasoning effort rows) in `build/Pre.app`.
- Live CLI checks (need confirmation before calling CLIs): real `claude --plugin-dir` loading Pre's bundled `plan` plugin; real `codex app-server` `skills/extraRoots/set` + `SkillUserInput` on `turn/start`; Antigravity `mode = "plan"`/`"accept-edits"`/`"auto"` enforcement via `session/set_config_option` and mode restoration on Ask; Codex per-turn `sandboxPolicy` + `approvalPolicy` switching across permission levels on one thread; **Allow for Session** on Claude (`updatedPermissions`), Codex (`acceptForSession` / `scope: "session"`), and Antigravity; and fresh-session recovery on an expired CLI session.
- Codex on app-server: the signed-out failure (everything else checked live on 2026-11-27).
- The Antigravity picker shows only Gemini 4 Neon, Orchestrator (Neon) and Claude Opus 5.5, because `PreHiddenModels.antigravity` hides the other nine, including Antigravity Default. Confirm those switches are what you meant.
- Antigravity Sign In… (`agy acp --login`), Codex real sign-in, Claude real sign-in, Deny and permission switching.
- Settings › Sidebar › Opening from the Sidebar layout (19 pickers plus footer, below the Sidebar section), and each placement for a file row click (Popup grows from the row), New Chat and New Terminal.
- Prior UI checks carry forward for chat context and split placement, model picker feel, AFM3 ranking and preview, worktrees, terminal scrolling, keyboard input methods and appearance.

## Log

## Plan pane Archive layout & capsule section bar · 2026-11-30

- **Milestone / Request** — Fix the large top gap when the Plan Archive section is empty and match the Plan section switcher to the app's capsule segment UI (`the archive section has a huge gap. also make the segmanets look more like other segment ui in the app`).
- **Changes** —
  - `Sources/Pre/PlanView.swift`: pinned `activePlanView` top-aligned with `.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)` and expanded `sectionBody(plan)` plus the empty `ContentUnavailableView`s in `PlanArchiveSection` and `PlanStepsWorkspace.stepDetailContainer` to `.frame(maxWidth: .infinity, maxHeight: .infinity)` so an empty Archive no longer vertically centers the whole Plan header + bar down the pane; replaced the `.pickerStyle(.segmented)` section bar in `PlanView.sectionBar` with the shared `CardHeaderCapsule` + `ToolbarTextSegment` inside a horizontal `ScrollView` (matching Settings, Problems, Tasks, and Worktrees).
- **Verified** —
  - `timeout 240 scripts/build-app.sh` built and signed `build/Pre.app`.
  - Verified live in `build/Pre.app` (`scripts/open-fixture-app.sh`) on a scratch workspace with 1 step and an empty archive: `PlanSectionPicker` frame stayed at `255,167,315,28` (`0 pt` shift) switching between Steps and Archive, and inspected one cropped screenshot confirming the top-pinned header, capsule segment bar, and centered `Archive Is Empty` body. Quit Pre and confirmed `! pgrep -x Pre`.
- **Needs human check** — Light-mode visual check of the Plan section capsule bar and narrow-pane horizontal scroll.
- **Next** — Start step **19h (Agent plan access and proposals)** as written in Current state.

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

## Step 19g: Plan pane · 2026-11-29

- **Milestone / Request** — Committed PLAN step **19f** (`0cfcf44`, `19f: structured JSON plan store`) and implemented PLAN step **19g (Plan pane)** (`commit and proceed`).
- **Pane layout decisions** —
  - **Persistent sidebar entry**: `SmartEntry.plan(for:)` is always included in `chatSidebarEntries` whenever `mainFolder != nil`, even before `.pre/plan/` exists (`detail: nil` when empty; `"Next: <title>"` / `"All steps done"` / `"No steps yet"` once created).
  - **Empty state**: centered header with an optional Goal text field, **New Plan** (creates `.pre/plan/` immediately with no chat), and **Draft with Agent** (opens a Read-only chat with the `plan` skill pinned so users can attach existing Markdown notes via `+`).
  - **Plan header**: inline editable Goal title, `+ Add Step`, undo/redo icon buttons (disabled when stack empty), overflow menu (`Archive Done Steps`, `Revise in Chat`, `Delete Plan…`), and collapsible `Intent` Markdown disclosure editor.
  - **Segmented section switcher**: `Steps (n) | Docs (n) | Decisions (n) | Log (n) | Archive`, keeping all five areas one click away without nesting panes.
  - **Responsive Steps layout**: at width `>= 660 pt`, a two-column split (`270–320 pt` grouped list on the left showing **Now** (`started`, `blocked`), **Next** (`todo` with `normal` priority), **Later** (`low`, `future`, `deferred`), and **Done** (`done`), paired with the **Step Detail** inspector on the right); at `< 660 pt` (narrow splits or popups), a single-column drill-down with a `← All Steps` bar.
  - **Step Detail inspector**: edits Title, Status (menu), Priority (picker), Instruction, Completion Check, Notes, Blockers (cycle-free `+ Add Blocker` menu, clickable blocker/blocks links, Blocker Note), and Linked Docs (`+ Link Doc` menu + `Choose File…` + Open in regular editor pane), plus read-only cross-links to related Decisions, Open Questions, Log entries, and step-linked Chats, and **Start in Chat** / **Move Up** / **Move Down** / overflow actions.
  - **Inline edit & undo boundary**: `PlanDraftBox` (`@StateObject`, avoiding `@State` under CLT macOS 27.2 SDK) keeps live keystrokes in the text field while focused (so `⌘Z` undoes typing natively) and commits a single `PlanOperation` on Return, blur, or disappear. Non-text actions resign non-editor text focus and record `planUndoSequence` so `Edit › Undo` / `Redo` (`⌘Z` / `⇧⌘Z`) seamlessly coordinates `PlanStore` undo alongside file-operation and sidebar-close undo. Multi-op drag-reorders across groups apply atomically as one undo step via `PlanStore.apply(_:label:actor:at:)`.
  - **CommandRegistry & menus**: added `KeyScope.plan` and 20 `EditorCommand` cases exposed in `CommandMenu("Plan")` (with `Step Status` submenu deduplicated in `⌘L` via `UnifiedMatch.commandMenu`) and `⌘L`.
- **Changes** —
  - `EditorCore`: added `Sources/EditorCore/PlanPaneState.swift` (`PlanPaneSection`, `PlanStepOrdering`, `PlanCommandContext`, `PlanOperation.actionTitle`); updated `PlanStore.swift` (atomic multi-op `apply(_:label:actor:at:)` preserving `createdID`, `undoActionTitle`/`redoActionTitle`, and canonical `PlanLocation.defaultPlanDirectory(for:)`); updated `CommandRegistry.swift`, `Keybindings.swift`, and `SmartEntry.swift`.
  - `Pre`: added `Sources/Pre/PlanView.swift`; updated `PlanUI.swift` (all Plan actions + `PlanCommands`), `WorkspaceWindow.swift`, `ChatsUI.swift`, `CommandRouting.swift`, `FileOperationsUI.swift`, `UnifiedMatches.swift`, and `PreApp.swift`.
  - Tests & docs: added `Tests/EditorCoreTests/PlanPaneTests.swift`; added `docs/help/09-plan.md` and updated `docs/help/08-chats.md`; updated `PLAN.md`, `docs/archive/PLAN-completed-steps.md`, and `HANDOFF.md` (moved 5 older log entries to `docs/archive/HANDOFF.md`).
- **Verified** —
  - `timeout 240 scripts/test.sh --filter 'PlanPaneTests|PlanStoreTests|CommandRegistryTests'` passed 27/27 tests in 4 suites (0.461 s), plus re-verified `PlanPaneTests|PlanStoreTests` (13/13 passed, 0.445 s) after fixing two bugs found during bundled-app testing: `PlanLocation.defaultPlanDirectory(for:)` trailing-slash canonicalization mismatch (which reset `planStore` before the first edit after `createPlan`) and `presentPlanError` overwriting `NSAlert(error:).messageText`.
  - `timeout 240 scripts/build-app.sh` built and signed `build/Pre.app` (`Pre Local Signing`); confirmed `build/Pre.app/Contents/Resources/Help/09-plan.md` is bundled.
  - Bundled app check in `build/Pre.app` (launched with `scripts/open-fixture-app.sh` on scratch workspace `/tmp/pre-plan-19g-test`): verified `Plan` is persistent before a plan exists; created a plan without a chat (`New Plan`); added 3 steps via `Plan › Add Step`; edited step 3 title to `"Verify persistence"` in place; reordered step 3 via `Plan › Move Step Up` (`order: 15`); blocked step 3 on step 1 via `Add Blocker` and marked it `Blocked` (`Plan › Step Status › Mark Step Blocked`); linked `DESIGN.md` via `Plan › Link Doc…` and clicked `Open` to open it in a regular editor pane; added and edited a Decision (`"Use one JSON file per item"`) and Log Entry (`"Verified Plan pane creation"`); marked step 3 `Done` (`Edit › Undo` showed `Undo Mark Step Done`, `Plan › Archive Done Steps` enabled); pressed `⌘Z` and verified `3.json` reverted to `"blocked"` with `Redo Mark Step Done`; quit and relaunched `build/Pre.app`, reopened `/tmp/pre-plan-19g-test`, verified all `.pre/plan/` items reloaded into the two-column Steps view (`Now (1)`, `Next (2)`, `Docs (1)`, `Decisions (1)`, `Log (1)`), and inspected single screenshots of the Log and Steps views. Cleaned up scratch files and verified `! pgrep -x Pre`.
- **Needs human check** — Trackpad drag-to-reorder feel within and across groups, narrow-pane/popup drill-down (`< 660 pt`), and light-mode appearance.
- **Note** — Under CLT + macOS 27.2 SDK, SwiftUI `@State` fails (`SwiftUIMacros` missing); `PlanView.swift` uses `@StateObject` (`PlanViewUIState`, `PlanDraftBox`) throughout. Step 19g changes are left uncommitted per `AGENTS.md`.
- **Next** — Start step **19h (Agent plan access and proposals)** as written in Current state.

## Step 19f: structured JSON plan store · 2026-11-29

- **Milestone / Request** — PLAN step 19f (`proceed with plan`): replace `ProjectPlan` and `.pre/plan.md` cleanly with a structured one-JSON-file-per-item plan store in `EditorCore` with zero backward-compatibility or Markdown importer code.
- **Schema & file layout** —
  - Default plan directory: `<mainCheckout>/.pre/plan/`, where `PlanLocation.mainCheckout(for:)` resolves linked Git worktrees (`.git` `gitdir:` → `commondir`) to the main checkout so a repository shares one local plan; `.pre/` stays out of Git via `PreFolder.prepare`. Local-only state stays outside the plan folder (`ChatSession.stepID` in `.pre/chats/<n>.json`; `PlanLocation.localStateDirectory(for:)` in `.pre/plan-local/`).
  - Files (all `schemaVersion: 1`, pretty-printed sorted-keys JSON, integer-millisecond RFC 3339 `updatedAt`, `updatedBy` encoded as `"human"` or `"agent:<name>"`): `plan.json` (`PlanOverview`), `current-state.json` (`PlanCurrentState`), `steps/<id>.json` (`PlanStep`, with `order: Double` spaced by 10, midpoint insertion and gap-collapse rebalancing, `status`: `todo|started|blocked|done|deferred`, `priority`: `normal|low|future`, `blockerStepIDs`, `blockerNote`, `archived`), `docs/<id>.json` (`PlanDoc`, workspace-relative path + `stepIDs`), `decisions/<id>.json` (`PlanDecision`, `decided|proposed|deferred` + `stepIDs`), `questions/<id>.json` (`PlanOpenQuestion` + `stepIDs`), `log/<id>.json` (`PlanLogEntry` + `stepIDs`). No Markdown or ops-log files are generated.
- **Changes** —
  - Added `Sources/EditorCore/PlanModels.swift`, `Sources/EditorCore/PlanOperations.swift` (`PlanOperation`, `PlanOperationEngine`, cycle detection, case-insensitive ID uniqueness, dangling-reference cleanup), and `Sources/EditorCore/PlanStore.swift` (`PlanLocation`, `PlanStore` with in-memory undo/redo touching only affected files, `PlanFolderWatcher` watching the nearest existing parent for live reload).
  - Updated `Sources/EditorCore/ChatSessions.swift` and `Sources/EditorCore/ChatArchive.swift` to store optional local `stepID` and query `sessions(forStep:)`.
  - Deleted `Sources/EditorCore/ProjectPlan.swift` and `Tests/EditorCoreTests/ProjectPlanTests.swift`.
  - Updated `Sources/Pre/PlanUI.swift`, `Sources/Pre/WorkspaceWindow.swift`, `Sources/Pre/ChatsUI.swift`, `Sources/Pre/ChatSuggestions.swift`, `Sources/EditorCore/SmartEntry.swift`, and `Sources/EditorCore/SettingsSchema.swift` onto `PlanStore` / `PlanDocument` / `PlanFolderWatcher` (removed `.pre/plan.md`, `Open plan.md`, and `Save as Project Plan`).
  - Added `Tests/EditorCoreTests/PlanStoreTests.swift` (8 tests), added `stepIDPersistsInLocalChatArchiveAndFiltersByStep` in `Tests/EditorCoreTests/ChatArchiveTests.swift`, and removed the obsolete parser test in `Tests/EditorCoreTests/AgentSkillsTests.swift`.
  - Updated `docs/help/08-chats.md`, `.agents/skills/agent-sessions/SKILL.md`, `PLAN.md`, and `docs/archive/PLAN-completed-steps.md`.
- **Verified** —
  - `timeout 180 swift build` succeeded (53.18 s).
  - `timeout 240 scripts/test.sh --filter 'PlanStoreTests|ChatArchiveTests|AgentSkillsTests'` passed 22/22 tests in 3 suites (0.435 s), covering every operation + in-memory undo/redo + dangling-ref restoration, `updatedAt`/`updatedBy` stamping, gap-collapse rebalancing, grouping/`nextStep`/`delegationPrompt`, real `git worktree add` resolution to main checkout, strict schema/ID/cycle/path validation, `PlanOperation` JSON round-trip, `PlanFolderWatcher` external create/edit/delete + own-write undo preservation, and local `ChatArchive.stepID`.
  - `timeout 180 scripts/test.sh --filter SettingsTests` passed 12/12 tests (0.010 s).
  - `grep -rn "ProjectPlan\|plan\.md" Sources Tests` returned no matches.
  - Verified Pre is not running (`! pgrep -x Pre`).
- **Note** — Per the 91da850 review, the bundled-app UI persistence/relaunch check for creating a plan and editing steps/decisions/docs/log moves to step **19g** once those in-place editing controls exist. The bundled `plan` skill text is intentionally unchanged until step **19h** switches it to `pre-mcp` tools.
- **Next** — Start step **19g (Plan pane)** as written in Current state.

## Review of the plan redesign and code cleanup · 2026-11-29

- Reviewed commits 91da850 and 90aa0af. The 19f completion check requires editing decisions, docs and log entries in the app, while 19g introduces those controls. Move that UI check to 19g. Removed the obsolete promise in DESIGN.md that Settings reads shortcut maps.
- `timeout 180 scripts/test.sh --filter 'MainAreaStateTests|ChatArchiveTests|SettingsTests|CommandRegistryTests'` passed 50 tests. Reviewed the UI paths in source.

## Remove backward-compatibility code and historic plan rows · 2026-11-29

- The human asked to clean up all code and plan text kept for backward compatibility or past states. Removed:
  - the pre–step-9 `UserDefaults` migration (`migrateLegacyUserDefaultsIfNeeded`, `PreFolder.keepOutOfGitKey`) and its `docs/TEMPORARY.md` entry;
  - the older `{command: key}` object form of `commands.keybindings` (`KeybindingEntry.replaces`, the `.object` case in `entries(from:)`, `objectList` accepting an object);
  - deprecated settings aliases (`SettingDescriptor.aliases`, `resolveDescriptor`, alias diagnostics and Settings search);
  - `ChatMessage`'s lenient decoder, `ChatArchive` accepting older versions and optional `pinnedSkills`/`pinnedContext`;
  - Optional `MainAreaLayout.histories`/`fractions` and `MainAreaStore.File.recentFolders`/`hidden`/`pinned`/`unpinned` that were Optional only for older files.
- Tests updated: keybinding tests now use the list form (`rebinding(_:)` helper in `CommandRegistryTests.swift`); dropped the alias assertions and `archiveWithoutOptionalPinsLoadsCleanly`.
- Skills: `.pre/` Git setting is `workspace.keepPreOutOfGit` (source-control skill, native-editor windows reference).
- `PLAN.md`: moved completed rows 8–19c to `docs/archive/PLAN-completed-steps.md` with one-line Done entries, and dropped the historic 2026-11-23 order note.
- `timeout 400 swift build` succeeded; `timeout 400 scripts/test.sh --filter 'SettingsTests|CommandRegistryTests|KeybindingEditingTests|EditorEditingTests|ChatArchiveTests|MainAreaStateTests|MainAreaLayoutTests|ChatSession'` passed 97 tests. Not checked in the bundle. Dev chats, layouts or keybindings saved in old shapes now fail to load (chat skipped, fresh layout, keybindings problem shown).

## Zero-compatibility rule covers planning; drop main-area.json key aliases · 2026-11-29

- The human asked whether the new AGENTS.md rule would have prevented planning an importer for the old format. It only covered code. Added two sentences to the **Zero backward compatibility** paragraph in `AGENTS.md`: don't propose compatibility work in plan steps, checks or designs, and the rule overrides any PLAN step, HANDOFF note or skill that asks for it (flag it to the human and correct the plan).
- Removed the last shim it named: the `CodingKeys` aliases in `MainAreaLayout` (`focusedView`/`nextViewID`) and `LocationMemory.Record` (`view`), and the test assertion that required the old keys. A dev `.pre/main-area.json` with old keys fails to decode and the window starts with a fresh layout.
- `timeout 300 swift build` succeeded; `timeout 240 scripts/test.sh --filter MainAreaStateTests` passed 20 tests. Not checked in the bundle.

**Note** — `MainAreaLayout.histories`/`fractions` are still Optional with comments about decoding older files. They weren't part of this change; make them non-optional when that code is next touched.

## Refine plan redesign: step 19i, MCP-only, and linked Docs · 2026-11-29

- Reviewed the plan redesign against the human's four issues. Moved **Plan folder setting** from step 27 into step **19i** (right after 19h, before 19e) so this repo's plan can live in a committed folder (e.g. `docs/plan/`) before removing `PLAN.md`, `DESIGN.md`, `HANDOFF.md` and `docs/archive/`.
- Dropped the `pre plan` CLI in favor of **MCP-only** (`pre-mcp` bundled stdio MCP server in `Pre.app`): propose mode wired automatically into Claude (`--mcp-config`), Codex (`-c mcp_servers`), and Antigravity (`mcpServers`) so Read-only / Plan chats can read and propose without shell access; direct mode for external agents; in-process `EditorCore` for on-device AFM3.
- Chose Option 1 for supplementary design docs: keep long-form specs (`DESIGN.md`, `docs/archive/DESIGN-history.md`) as ordinary repo Markdown files linked from a **Docs** list in the plan store (linkable to steps, opened in a regular editor pane, exposed via `pre-mcp`), rather than shredding `DESIGN.md` into JSON or deleting it in 19i; also made all Plan pane sections editable in place in 19g.
- Added a standing **Zero backward compatibility** rule to `AGENTS.md` (symlinked by `CLAUDE.md`) forbidding any legacy format parsers, schema migrations, deprecated aliases, or repo-specific importers in `EditorCore`/`Pre`. Removed the Markdown/legacy `.pre/plan.md` importer completely from `19f` and `docs/plan-system.md`; this repo's one-time conversion happens outside the app in `19i`.
- Simplified undo/links/completion UX: in-memory session undo only (no persisted ops log; external `pre-mcp` writes stamp `updatedAt`/`updatedBy` and reload via the folder watcher), `stepID` stored on local `ChatArchive` metadata rather than inside plan JSON (with optional `stepIDs` on Docs/Decisions/Log), and a quiet secondary action for proposing step completion after a delegated turn.
- Updated `AGENTS.md`, `PLAN.md` (19f–19i, removed 27), `docs/plan-system.md`, and `HANDOFF.md`. No code changed.

## Settle the open plan-system questions · 2026-11-29

- The human decided: the import marks completed steps done; changes from agents outside Pre apply directly; the old Markdown files are removed after 19h. Recorded in `docs/plan-system.md` (Decided after review) and in the 19f and 19h rows of `PLAN.md`.
- No code changed.

## Redesign the plan system as steps 19f–19h · 2026-11-29

- The human's issues with the plan system: plans start only from a chat, agent updates aren't controllable, manual control means editing Markdown, and progress, history and design aren't organized. After discussion the human chose a local JSON store with a Plan pane and agent proposals. `.pre/` stays local, and a Plan Folder setting for a committed plan comes later.
- `PLAN.md`: replaced the 19f row with **19f** plan store and import, **19g** Plan pane and **19h** agent plan access and proposals (`pre plan`), then 19e. Added **27. Plan folder setting (future)**. `docs/plan-system.md` now records the reasons, decisions, open questions and import notes, replacing the earlier gap list.
- No code changed, nothing built or tested.

**Note** — `PLAN.md`/`HANDOFF.md` stay this repo's working documents until 19h switches `CLAUDE.md` to `pre plan`. Open: which imported steps to mark done (8–19c are complete but unmarked), whether proposals from agents outside Pre queue or apply, and whether the old Markdown files are removed after 19h.

**Next** — Start 19f as written in Current state.

## Put 19f before 19e; draft the 19f gap list · 2026-11-29

- Human asked whether 19e or 19f should come first and agreed with 19f first: saving a plan rewrites `.pre/plan.md` and drops content, step 20 needs stable step IDs and checks, and nothing depends on 19e. Swapped the rows in `PLAN.md` and updated their order and Next notes.
- Read `ProjectPlan.swift`, `PlanUI.swift`, the `plan` skill, Save as Project Plan in `ChatsUI.swift` and the structure of this repo's planning documents. Wrote the gap list in `docs/plan-system.md`. Key findings: `PLAN.md` doesn't parse at all (no `Goal:` line, steps are table rows); rows 8–19c are complete but unmarked, and only HANDOFF prose says so; row order isn't ID order (19d before 19c); HANDOFF entries are free bullets, not labelled fields, and the archive isn't in date order.
- No code changed, nothing built or tested.

**Next** — Agree decisions A–D in `docs/plan-system.md` with the human, then start building 19f.

## Arrow keys in the sidebar stay Last Used · 2026-11-29

- Review of the uncommitted Open … In fixes found that routing List selection through `openSidebarCommand` made each ↓ press with a split setting split the just-created pane again (five presses, five panes), and Popup stopped arrow browsing after one press. The human chose to restore the previous `displayedSelection` setter in `WorkspaceWindow.swift`, so arrow keys open as Last Used; the builds, Home and ⌘L terminal-history fixes stay. Footer, help 06, native-editor skill and Current state now say sidebar clicks.
- `swift build` succeeded. Not checked in the bundle.

## Review fixes for Open … In placement · 2026-11-29

- Reviewed `768b2e1` and `5c7e808` and fixed all four findings:
  1. `Sources/Pre/WorkspaceWindow.swift`: routed sidebar `List` selection changes (`displayedSelection.set`) through `model.openSidebarCommand(entry, nil)` so sidebar Up/Down arrow navigation respects `Open … In` (including Popup growing from the row), without changing initial window/folder opening via `selectionChanged(to:)`.
  2. `Sources/Pre/TasksUI.swift`: passed `asConfigured: true` in `showTaskRun(_:splitting:)` so running a build respects **Open Builds In**.
  3. `Sources/Pre/WorkspaceWindow.swift`: passed `asConfigured: true` in `showHome()` so **Go › Home** (`⇧⌘H`) respects **Open Home In**.
  4. `Sources/Pre/UnifiedMatches.swift`: passed `asConfigured: true` for `terminalHistory` matches in `⌘L` so past terminals respect **Open Terminals In**.
  5. Updated the **Opening from the Sidebar** footer (`Sources/Pre/SettingsView.swift`), `docs/help/06-settings.md`, and `.agents/skills/native-editor/SKILL.md` to match.
- Verified with `timeout 180 swift build` (succeeded cleanly in 55.60 s). Not exercised interactively in `build/Pre.app` yet. Left uncommitted per AGENTS.md.

## Remove the configuration problems banner · 2026-11-29

- The human found the cut-off paths at the bottom of the window useless. They were unknown-key diagnostics for four keys left in the global `settings.json` by earlier builds of this session. Rewrote that file to the per-kind keys (backup `/tmp/pre-settings-backup.json`). Removed the `PreConfigurationProblemsBanner` inset from `configuredSplit` (`WorkspaceWindow.swift`); the messages remain in Problems and Settings › General › Settings Diagnostics. The `gitProblem` line in the same inset stays. Settings help now says where settings mistakes appear.
- `swift build` succeeded. Not checked in the bundle.

## Sidebar-only scope; restore Open Find Results In · 2026-11-29

- The human agreed that Open Find Results In is not a duplicate: it places a match relative to Find, and inheriting Open Files In made Full Area or a split put away or split the Find pane. Restored `find.openResultIn`, `FindResultOpenMode`, its test, `FindInFilesView.swift` and PLAN.md to 768b2e1. Projects file/folder opens no longer use the setting. Renamed the section Opening from the Sidebar with a footer naming its routes. Updated help 01/06, DESIGN and the native-editor skill.
- `swift build` succeeded; `timeout 240 scripts/test.sh --filter 'configuredPlacementPreservesLastUsed|builtInSchemaIsValid|findOpenResultInSetting'` passed 3 tests. Bundle not checked visually.
- Then moved the Opening from the Sidebar section below the Sidebar section (`sidebarSections` in `SettingsView.swift`); `swift build` succeeded.

## One Open … In setting per entry kind; remove Open Find Results In · 2026-11-29

- Human asked for every entry kind to be configurable on its own and for duplicate options elsewhere to be removed. Replaced `EntryPlacementGroup` with `SmartEntry.Kind.placementOrder`/`placementKey`/`placementTitle`/`placementDetail` (`SettingsSchema.swift`). Removed `find.openResultIn`, `FindResultOpenMode` and its test; `WorkspaceWindowModel.findResultPlacement` derives Find's default from Open Files In and `open(_:splitting:asConfigured:placement:)` takes an explicit placement. Find's hint, ⌥/⌘-click and hover buttons use `EntryPlacement`. No other setting duplicated placement (retention, visible counts and ordering do different jobs). Updated help 04/06, DESIGN, PLAN rows 12 and 16 and the native-editor skill.
- `swift build` succeeded; `timeout 240 scripts/test.sh --filter 'configuredPlacementPreservesLastUsed|builtInSchemaIsValid'` passed 2 tests (every kind has a descriptor). Not checked in the bundle: three earlier rounds couldn't reach the Settings view by coordinates.

## Open … In settings for every sidebar entry group · 2026-11-29

- Human asked to review the uncommitted New Terminal placement change and apply similar settings to all sidebar entries. Review found no issues that matter. Generalized `NewTerminalPlacement` to `EntryPlacement` plus `EntryPlacementGroup(kind:)` (`SettingsSchema.swift`), `MainAreaState.open(_:placement:)` (an already-shown entry is only focused), and `WorkspaceWindowModel.open(_:splitting:asConfigured:)` with `configuredPlacement(for:)`/`opensAsPopup(_:)`. Applied at sidebar row clicks (`openSidebarCommand`, Popup grows from the row), Go menu, unified input Sidebar matches, Projects file/folder opens, New Chat and New Terminal. Settings › Sidebar gets an Opening Entries section. Updated help 01/04/06, DESIGN and the native-editor skill.
- `swift build` succeeded; `timeout 240 scripts/test.sh --filter 'configuredPlacementPreservesLastUsed|builtInSchemaIsValid'` passed 2 tests. `scripts/build-app.sh` built the bundle; the Settings page itself wasn't seen (see Needs human check). Pre quit and confirmed exited.

## Configure New Terminal in Sidebar settings · 2026-11-29

- Added the Sidebar settings category, moved existing sidebar options there and added `sidebar.newTerminalPlacement`. New Terminal uses the chosen placement. An explicit directional open takes precedence. Full Area minimizes the other panes while their sessions and buffers stay available. Fixed choices preserve Last Used.
- Updated the terminal, workspace and settings help, DESIGN and the native-editor skill. `timeout 150 scripts/test.sh --filter 'configuredNewTerminalPlacementPreservesLastUsed|builtInSchemaIsValid'` passed both tests, covering all seven options and the settings schema.

## Remember intentional pane placement · 2026-11-29

- The human clarified that a terminal expanding as other panes close must preserve the chosen split. MainAreaState now records placement on explicit drops and directional opens. Opening, navigating and expanding a popup can reuse a placement. A lone surviving pane can split again on the chosen edge. Updated the workspace help and DESIGN.
- Verified with `timeout 150 scripts/test.sh --filter 'MainAreaStateTests|renamedEntryKeepsItsPaneMemoryAndRecentSlot'`. All 20 tests passed, including the full-window case for chats and terminals. Built with `scripts/build-app.sh` and launched via `scripts/open-fixture-app.sh`. In a scratch workspace restored with one full-window file and a saved bottom terminal split, File › New Terminal kept the file above the new terminal. Confirmed the vertical split and preserved bottom edge in .pre/main-area.json. Quit Pre and verified exit.

## Remember pane locations for new sessions · 2026-11-29

- Fixed New Chat and New Terminal placement in `MainAreaState.swift`. Each session records its placement under the stable launcher ID so future sessions can reuse it. Updated workspace help.
- `timeout 150 scripts/test.sh --filter newSessionsReuseSavedSplit` passed for both commands, including reuse after focus changes and split recreation after encoding, decoding and removing old session IDs. `scripts/build-app.sh` produced the signed bundle.
- Opened a scratch workspace with saved pane locations in fixture mode. UI automation did not confirm session creation in those panes. Pre exited.

