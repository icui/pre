# Implementation handoff

## Current state

- Steps 1–19d, **19c**, and **19f** are complete. Claude (`ClaudeSessionPool`), Codex (`codex app-server`), and Antigravity (`agy acp`) run as persistent processes (one per provider per window on `AgentConnection.swift`, or one per chat for Claude) with per-chat model/effort pickers, Settings defaults, Allow / Allow for Session / Deny approvals, expired-session recovery, and steering (Codex & Antigravity; Claude queues).
- **Unified Permission Manager + pure standard `SKILL.md` skills** (2026-11-29): `AgentPermissionLevel` (`readOnly`, `ask`, `acceptEdits`, `auto`) and `AgentPermissionManager` (`AgentPermissions.swift`), `agent.permissionLevel` (default `"ask"`), composer permission menu, `+` picker Skills section, `ChatSkillPill` pills, and **Settings › Agents › Skills** (`Bundled`, `Global`, `.agents`, `.pre`; `.pre/skills` overrides `.agents/skills`). Configurable per-provider idle timeout: `agent.{claude,codex,antigravity}.idleTimeoutMinutes` (defaults: Claude 15 min, Codex/Antigravity Off).
- **Structured JSON plan store (19f)** (2026-11-29): replaced `ProjectPlan` / `.pre/plan.md` with `PlanModels.swift`, `PlanOperations.swift`, and `PlanStore.swift` in `EditorCore` (zero backward compatibility / Markdown importers). Default folder is `<mainCheckout>/.pre/plan/` (`PlanLocation.mainCheckout(for:)` resolves linked Git worktrees to the main checkout); local-only state lives outside the plan folder (`ChatSession.stepID` in `.pre/chats/<n>.json`; `PlanLocation.localStateDirectory(for:)` in `.pre/plan-local/`). One JSON file per item (`schemaVersion: 1`, integer-millisecond ISO-8601 `updatedAt`, `updatedBy` `"human"` or `"agent:<name>"`): `plan.json`, `current-state.json`, `steps/<id>.json` (`order: Double` per step), `docs/<id>.json`, `decisions/<id>.json`, `questions/<id>.json`, `log/<id>.json`. Typed `PlanOperation` reducer (`PlanOperationEngine`) with in-memory undo/redo and `PlanFolderWatcher` live reload.
- All provider/account calls, including login-status probes, need the human’s confirm button per AGENTS.md. Use fixture executables via `scripts/open-fixture-app.sh` for automated checks. Run `scripts/test.sh` with a timeout and filter. Test the bundle in `build/Pre.app` and quit it afterwards. Commit only on request.
- Order (2026-11-29): **19g** Plan pane → **19h** agent plan access and proposals (`pre-mcp`) → **19i** Plan folder setting (and one-time conversion of this repo's `PLAN.md`/`HANDOFF.md` outside the app) → **19e** suggested model per message → **20** change review. Design in `docs/plan-system.md`. Repo is `icui/pre` (origin, SSH).
- Terminology (2026-11-29): a main-area tile is a **pane** (popups float, splits divide). `.pre/main-area.json` uses pane key names (`focusedPane`, `nextPaneID`, `pane`). Reserve "view" for SwiftUI/AppKit views, the View menu and file view modes.
- Settings › Sidebar › Opening from the Sidebar has one Open … In picker per `SmartEntry.Kind` (19, `sidebar.placement.<kind>`). Only sidebar row clicks (arrow-key selection stays Last Used), the Go menu (including Home), ⌘L Sidebar/terminal-history matches, New Chat/New Terminal, and running builds pass `asConfigured: true`.
- Minor follow-ups noted in earlier reviews: Settings search skips Skills for the new folder keywords (review of 45306d6); Settings help omits the open-split counting rule (recheck of d1b84ad/538505b).
- **Next** — Start PLAN step **19g (Plan pane)**: read the 19g row and `docs/plan-system.md`, make the Plan entry persistent with New Plan and Draft with Agent empty states, show Now / Next / Later / Done step groups plus Docs, Decisions, Log and Archive, add in-place editing for all sections and step details (title, instruction, check, notes, status menu, blockers, linked Docs, related log/decisions/docs/chats), add/delete/drag-reorder steps, ⌘Z undo, Archive Done Steps, route every action through `CommandRegistry`, and update the Chats and Plan help topics. It works when `scripts/test.sh` covers grouping, ordering and command availability, and in `build/Pre.app` creating a plan without a chat, adding/reordering/blocking steps, linking and opening a repo Markdown doc, editing a decision and log entry, marking done, undoing, and relaunching persists to `.pre/plan/` and reloads cleanly.

**Needs human check**
- Visual layout & interaction of the composer permission menu, `+` picker Skills section, `ChatSkillPill` pills, and **Settings › Agents** (**Permissions**, **Skills**, Idle Timeout steppers, and Antigravity / Codex reasoning effort rows) in `build/Pre.app`.
- Live CLI checks (need confirmation before calling CLIs): real `claude --plugin-dir` loading Pre's bundled `plan` plugin; real `codex app-server` `skills/extraRoots/set` + `SkillUserInput` on `turn/start`; Antigravity `mode = "plan"`/`"accept-edits"`/`"auto"` enforcement via `session/set_config_option` and mode restoration on Ask; Codex per-turn `sandboxPolicy` + `approvalPolicy` switching across permission levels on one thread; **Allow for Session** on Claude (`updatedPermissions`), Codex (`acceptForSession` / `scope: "session"`), and Antigravity; and fresh-session recovery on an expired CLI session.
- Codex on app-server: the signed-out failure (everything else checked live on 2026-11-27).
- The Antigravity picker shows only Gemini 4 Neon, Orchestrator (Neon) and Claude Opus 5.5, because `PreHiddenModels.antigravity` hides the other nine, including Antigravity Default. Confirm those switches are what you meant.
- Antigravity Sign In… (`agy acp --login`), Codex real sign-in, Claude real sign-in, Deny and permission switching.
- Settings › Sidebar › Opening from the Sidebar layout (19 pickers plus footer, below the Sidebar section), and each placement for a file row click (Popup grows from the row), New Chat and New Terminal. Clicks by System Events coordinates did not reach the Settings view after three rounds, so this wasn't seen in the bundle.
- Prior UI checks carry forward for chat context and split placement, model picker feel, AFM3 ranking and preview, worktrees, terminal scrolling, keyboard input methods and appearance.

## Log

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

## Fix both pane header findings · 2026-11-29

- Protected all main/reference roots in the shared mutation guard in `FileOperationsUI.swift`. Path-menu reveals now select the child in `FileExplorer.swift` while keeping List and Icons at the parent. Updated `docs/help/01-workspaces.md`.
- Verified with `scripts/build-app.sh` and the signed bundle. Opened a scratch Project with its parent registered as a reference. Right-clicking the main pane header omitted Rename, Duplicate and Move to Trash. In List and again in Icons, opened `Sources/Sample.swift`, ⌘-clicked the title and chose Project. Accessibility reported the Sources row and icon selected in Project. Quit Pre and checked `! pgrep -x Pre`.

## Review of 44e3d07 · 2026-11-29

- Reviewed the pane header commands with `git show 44e3d07` and traced their handlers in FileOperationsUI.swift. With a parent of the main folder added as a reference, the main folder header offers Move to Trash. Choosing an ancestor in List or Icons clears selection for a child directory despite the documented selection behavior.
- Source review only for these interactions. No destructive UI action exercised. The planned next implementation step remains 19e.

## Pane header context menu and ⌘-click path popup · 2026-11-29

- **Request** — Add right-click context menu (editor/file actions + Enclosing Folders submenu) and Finder-style ⌘-click parent folder popup on file and folder pane/popup headers.
- **Changes** —
  1. `Sources/EditorCore/FileOperations.swift` & `Tests/EditorCoreTests/FileOperationsTests.swift`: added `FileOperations.EnclosingFolder`, `FileOperations.enclosingFolders(for:)` (walks up to `/`), and `FileOperations.relativePath(of:from:)`, with unit tests.
  2. `Sources/Pre/FileOperationsUI.swift`: added `openFolder(_:selecting:)`, `relativePath(for:)`, and `copyToPasteboard(_:)`.
  3. `Sources/Pre/PaneHeaderMenus.swift` & `Sources/Pre/PopupLayer.swift`: added `PaneHeaderContextMenu` (right-click on file/folder pane or popup headers: `Open Folder` / `Open Enclosing Folder`, `Enclosing Folders` submenu, `Reveal in Finder`, `Copy Path`, `Copy Relative Path` when inside main/reference folder, `.pre` actions on main folder, chat/file/folder mutations, and Minimize/Expand/Pin/Close pane controls) and `PaneTitlePathPopup` (⌘-click on file/folder pane title shows Finder-style `NSMenu` path hierarchy opening any ancestor folder with its child selected).
  4. `docs/help/01-workspaces.md`: documented right-clicking file/folder pane headers and ⌘-clicking pane titles.
- **Verified** — `timeout 180 scripts/test.sh --filter FileOperationsTests` passed 11/11 tests (0.073 s) and `swift build` succeeded. Built `build/Pre.app` (`scripts/build-app.sh`) and verified interactively on a scratch workspace (`/tmp/pre-pane-menu-test/proj/Sources/Pre/Sample.swift`): right-click menus on main folder, dynamic subfolder (`Sources`), and file (`Sample.swift`) panes showed expected items and `Enclosing Folders` submenus; `Copy Relative Path` copied `Sources/Pre/Sample.swift`; ⌘-clicking `Sample.swift`'s title showed the Finder-style path stack and clicking `Sources` opened `Pane: Sources`. Pre quit cleanly and verified exited (`! pgrep -x Pre`). Left uncommitted per AGENTS.md.
- **Needs human check** — Confirm feel and positioning of the right-click menu and ⌘-click path popup on both docked panes and floating popups (including light/dark icon contrast and drag interaction on pane titles).

## Standardize "pane" for main-area tiles · 2026-11-29

- **Request** — Use one standard term for the views inside the main area ("pane"), everywhere.
- **Changes** — Renamed pane-sense identifiers in `Sources` and `Tests` (`ViewID`→`PaneID`, `focusedView`→`focusedPane`, `leadingView`, `keepsView`, `cameFromView`, `ViewCloseAction`→`PaneCloseAction` in `Sources/EditorCore/PaneClose.swift` (+ `PaneCloseTests.swift`), `closeView`/`requestCloseView`/`minimizeView`/`focusView`, `KeyContext.pane`/`paneScope`, `UnsavedChanges.Scope.pane`, `Popup.Origin.pane`, `ChatAttachment.Kind.pane` (raw value still `"view"`), test names and local pane-ID variables). `MainAreaLayout` and `LocationMemory.Record` got `CodingKeys` so saved layouts keep loading. UI text: **Close Pane**, **Expand Popup to Pane**, **Expand to Pane**, "open in a pane", empty state "Nothing Open", sidebar limit descriptions, AFM3 ranking prompt ("Focused pane"). Docs: DESIGN.md (terminology decision in §6, §2 tables), PLAN.md, `docs/help/01-workspaces.md` (retitled "Folders and panes", new pane/popup paragraph), 04, 06, 08, and the native-editor, agent-sessions, source-control and process-runner skills. Archives and older log entries left as history.
- **Verified** — `swift build` clean. `timeout 400 scripts/test.sh --filter "MainAreaState|MainAreaLayout|PopupPlace|PaneClose|DiskChanges|UnsavedChanges|SidebarClose|GitStatus|CommandRegistry|FolderEntry|Settings|PopupPlacement|InterfaceIntelligence"`: 142 tests in 18 suites passed, including a new check that the saved JSON keeps the old key names. `scripts/build-app.sh`, launched with `-PreSidebarFixture minimal`; System Events lists **Close Pane** and **Expand Popup to Pane** in the File menu. Pre quit afterwards.
- **Needs human check** — Open the human's real workspace once to confirm its saved layout and pins restore after the rename.

## Open Enclosing Folder on sidebar folder entries · 2026-11-29

- **Request** — Add **Open Enclosing Folder** to sidebar folder entries (including `.mainFolder`, `.referenceFolder`, and `.folder`), plus `File › Open Enclosing Folder` and help docs.
- **Changes** —
  1. `Sources/Pre/FileOperationsUI.swift`: added `enclosingFolderTarget(for:)`, `canOpenEnclosingFolder(_:)`, and `openEnclosingFolder(_:)`, opening the folder's parent with that folder selected (expanding it in Columns mode so Column 2 shows its contents, selecting it in Outline mode, and leaving selection `nil` in List/Icons so the enclosing folder stays visible). Updated `openContainingFolderTarget` to include `isEnclosing` and target the enclosing folder when a folder view has no item selected or a folder entry is active/selected.
  2. `Sources/Pre/SmartEntrySidebar.swift`: added **Open Enclosing Folder** right above **Reveal in Finder** in the `entry.kind.showsExplorer` context menu (`.mainFolder`, `.referenceFolder`, `.folder`), disabled only at `/`.
  3. `Sources/Pre/WorkspaceCommands.swift`: titled the File menu item **Open Enclosing Folder** when `openContainingFolderTarget?.isEnclosing == true` (and **Open Folder** otherwise), sharing the `.openContainingFolder` command and shortcut.
  4. `docs/help/01-workspaces.md`: documented **Open Enclosing Folder** on sidebar folder entries and in the File menu.
- **Verified** — `timeout 180 swift build` succeeded cleanly (58.53 s). Interactive context-menu and explorer-mode behavior in `build/Pre.app` not exercised yet. Verified Pre is not running (`pgrep -x Pre`). Left uncommitted per AGENTS.md.
- **Needs human check** — Right-click main, reference, and dynamic folder entries in the sidebar to verify **Open Enclosing Folder** opens the parent folder with the child folder selected (in Columns/Outline) or visible (in List/Icons), and verify **File → Open Enclosing Folder** when a folder view has no selection.
