# Implementation handoff

## Current state

- Steps 1–19d and **19c** are complete. Claude (`ClaudeSessionPool`), Codex (`codex app-server`), and Antigravity (`agy acp`) run as persistent processes (one per provider per window on `AgentConnection.swift`, or one per chat for Claude) with per-chat model/effort pickers, Settings defaults, Allow / Allow for Session / Deny approvals, expired-session recovery, and steering (Codex & Antigravity; Claude queues).
- **Unified Permission Manager + pure standard `SKILL.md` skills** (2026-11-29): replaced Chat Modes (`ChatProfile`/`ChatProfiles`/`ChatAutonomy`, `agent.chatMode`/`agent.chatModes`, and redundant `agent.claude.permissionMode`/`agent.codex.approvalPolicy`) with `AgentPermissionLevel` (`readOnly`, `ask`, `acceptEdits`, `auto`) and `AgentPermissionManager` (`Sources/EditorCore/AgentPermissions.swift`), `agent.permissionLevel` (default `"ask"`, `agentPolicy: .readOnly`), and the composer permission menu. Skills keep strictly standard `SKILL.md` frontmatter (`name` + `description` only, no `autonomy` hint), own all reusable instructions, attach/detach per chat via the composer `+` picker (`ChatContextPicker`) and removable `ChatSkillPill` pills, and are listed read-only in **Settings › Agents › Skills** (`AgentSkillsSection`) with distinct source badges (`Bundled`, `Global`, `.agents`, `.pre`; `.pre/skills` overrides `.agents/skills`), Open, Reload, and separate Global / `.agents/skills` / `.pre/skills` Open Folder buttons (opening in Pre's folder view). `ChatArchive` bumped to v4 (`permission` + `pinnedSkills`).
- Configurable per-provider idle timeout (2026-11-29): `agent.{claude,codex,antigravity}.idleTimeoutMinutes` (defaults: Claude **15 min**, Codex **0 / Off**, Antigravity **0 / Off**), wired into `ClaudeSessionPool`, `AgentConnection`, `AgentProviderDescriptor`, and Settings › Agents; updates live without interrupting running turns and resumes transparently on the next message.
- Codex/Antigravity connection is no longer replaced while a turn runs when only skill folders changed (`AgentLaunchSpec.ignoringSkillFolders`, `AgentConnection.hasTurns`); the new roots apply on the first send after it's idle. The other two 19c review items are also fixed: on-device skill selection skips unpinned skills when a Pre Help passage matches (name weight stays 4, so “Plan the release” still attaches `plan`), and `SyntaxPreferences` watches global `skills/` to trigger `reloadSkills()` in open windows.
- All provider/account calls, including login-status probes, need the human’s confirm button per AGENTS.md. Use fixture executables via `scripts/open-fixture-app.sh` for automated checks. Run `scripts/test.sh` with a timeout and filter. Test the bundle in `build/Pre.app` and quit it afterwards. Commit only on request.
- Order (2026-11-29, the human's request): **19f** plan store → **19g** Plan pane → **19h** agent plan access and proposals → **19i** Plan folder setting → **19e** suggested model per message → **20** change review. The plan redesign is in `docs/plan-system.md` (JSON store in `.pre/plan/` by default, movable to a committed folder in 19i, no generated Markdown, MCP-only `pre-mcp` for agents). Decided: **zero backward-compatibility or migration code** in `EditorCore`/`Pre` (standing rule now in `AGENTS.md` — drop `.pre/plan.md` and repo-specific importers completely; convert this repo's files once outside the app in 19i); MCP-only (`pre-mcp` propose mode inside Pre, direct mode outside Pre, no `pre plan` CLI); keep `DESIGN.md` as a linked repo Markdown doc under Docs; move this repo's plan to a committed folder before removing `PLAN.md`/`HANDOFF.md` and their archives in 19i. Repo is `icui/pre` (origin, SSH).
- The three findings from the review of 8e91582 were rechecked in the working tree. The Codex Accept Edits wording is fixed (text only, mapping still `on-request`); Revise in Chat now keeps Read-only across a provider switch (`ChatSession.readOnlyChosen`); Auto now describes provider-specific access, including Codex Full Access.
- Both pane header findings from 44e3d07 are fixed and checked in the bundled app.
- Review of 45306d6 found that Settings search skips Skills for the new folder keywords. See the review entry below.
- Terminology (2026-11-29): a main-area tile is a **pane** (popups float, splits divide). Code, UI, help, DESIGN/PLAN and skills now say pane (`PaneID`, `focusedPane`, `PaneCloseAction`, Close Pane); `.pre/main-area.json` keeps its old `focusedView`/`nextViewID`/`view` keys via `CodingKeys`. Reserve "view" for SwiftUI/AppKit views, the View menu and file view modes.
- Recheck of d1b84ad and 538505b fixes: Find in Files menus corrected. Open split rows now survive recent-file trimming. Workspaces help explains the new counting rule, Settings help still omits it.
- Settings › Sidebar › Opening from the Sidebar has one Open … In picker per `SmartEntry.Kind` (19, `sidebar.placement.<kind>`, order in `SmartEntry.Kind.placementOrder`): Last Used (default), Full Area, four splits, Popup. Only sidebar row clicks (arrow-key selection stays Last Used), the Go menu (including Home), ⌘L Sidebar/terminal-history matches, New Chat/New Terminal, and running builds pass `asConfigured: true`; Projects, Find matches (own `find.openResultIn`), Problems, Changes and history keep their own placement. Fixed choices never touch the remembered placement.
- **Next** — Start PLAN step **19f (plan store)**: read the 19f row and `docs/plan-system.md`, replace `ProjectPlan` / `.pre/plan.md` cleanly with the typed-operation JSON store in `EditorCore` (steps, linked Docs, decisions, open questions, handoff log, in-memory undo, `updatedAt`/`updatedBy` metadata, worktree resolution, folder watcher — zero backward-compatibility or Markdown importer code). It works when `scripts/test.sh` passes for all operations, undo, worktree resolution, folder watching, linked docs, and schema round trip.

**Needs human check**
- Visual layout & interaction of the new composer permission menu, `+` picker Skills section, `ChatSkillPill` pills (composer + transcript), and **Settings › Agents** (**Permissions** + **Skills** sections, Idle Timeout steppers, and Antigravity / Codex reasoning effort rows) in `build/Pre.app`.
- Live CLI checks (need confirmation before calling CLIs): real `claude --plugin-dir` loading Pre's bundled `plan` plugin; real `codex app-server` `skills/extraRoots/set` + `SkillUserInput` on `turn/start`; Antigravity `mode = "plan"`/`"accept-edits"`/`"auto"` enforcement via `session/set_config_option` and mode restoration on Ask; Codex per-turn `sandboxPolicy` + `approvalPolicy` switching across permission levels on one thread; **Allow for Session** on Claude (`updatedPermissions`), Codex (`acceptForSession` / `scope: "session"`), and Antigravity; and fresh-session recovery on an expired CLI session.
- Codex on app-server: the signed-out failure (everything else checked live on 2026-11-27).
- The Antigravity picker shows only Gemini 4 Neon, Orchestrator (Neon) and Claude Opus 5.5, because `PreHiddenModels.antigravity` hides the other nine, including Antigravity Default. Confirm those switches are what you meant.
- Antigravity Sign In… (`agy acp --login`), Codex real sign-in, Claude real sign-in, Deny and permission switching.
- Settings › Sidebar › Opening from the Sidebar layout (19 pickers plus footer, below the Sidebar section), and each placement for a file row click (Popup grows from the row), New Chat and New Terminal. Clicks by System Events coordinates did not reach the Settings view after three rounds, so this wasn't seen in the bundle.
- Prior UI checks carry forward for chat context and split placement, model picker feel, AFM3 ranking and preview, worktrees, terminal scrolling, keyboard input methods and appearance.

## Log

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

## Recheck of open split retention · 2026-11-29

- Reviewed file opening, protected recent IDs and sidebar resolution. Open splits survive recent-file trimming and the Find in Files menu correction is intact. Settings help still describes visible limits as total counts.
- `timeout 120 scripts/test.sh --filter 'recentFilesPreservesOpenAndPinnedEntriesPastLimit|openEntriesAreExcludedFromLimits'` passed both tests. Checked wiring in source, without a UI run.

## Recheck of sidebar and Open Folder fixes · 2026-11-29

- Checked the working-tree changes against the three findings. Each Find in Files context menu now has one Open Folder wired to the file URL. An open file evicted after 20 other files still fails rawEntry resolution before ranking. Workspaces help explains the limit exception but Settings help still describes a total.
- Verification by source inspection and `timeout 120 scripts/test.sh --filter 'newlyOpenedFolderAppearsImmediatelyWhileSidebarIsHeld|openEntriesAreExcludedFromLimits'` (both passed). UI not exercised.

## Review fixes for Open Folder · 2026-11-29

- **Request** — Review the last two commits and fix the findings.
- **Changes** — `Sources/Pre/FindInFilesView.swift`: removed the duplicated **Open Folder** item from the file-header context menu and added **Open Folder** to match-row context menus (the `onOpenFolder` handler was passed but unused). `docs/help/01-workspaces.md`: Open Folder is offered on files in a subfolder of **Projects**, not on nested folders themselves.
- **Verification** — `swift build` succeeded. Menus not checked in the app.
- **Needs human check** — Right-click a Find in Files header and a match row: one **Open Folder** each, opening the file's folder with the file selected.

## Review of d1b84ad and 538505b · 2026-11-29

- Reviewed Open Folder and sidebar visibility. Opening 20 other files in a second split evicts the first split's file from RecentFiles, leaving sidebarList unable to resolve it. Find in Files wires Open Folder twice on the file header and omits it on match rows. Settings help omits the open-view exception to visible counts.
- Verified by source inspection. `timeout 120 scripts/test.sh --filter 'DynamicSidebarOrderTests|CommandRegistryTests|FolderEntryTests'` passed 25 tests. UI reproduction was not run. Quit Pre and checked it had exited.

## Show any opened view in sidebar immediately with highlight · 2026-11-29

- **Request** — Make opened folder entries (and systematically any entry opened as a view or popup) appear immediately in the sidebar with proper selection highlight, without waiting for an AFM3 update or leaving the sidebar.
- **Changes** —
  1. `Sources/EditorCore/DynamicSidebarOrder.swift`: added `openIDs: Set<String> = []` to `DynamicSidebarOrder.sorted(...)`. Entries currently open in a view or popup are excluded from group limits (both fixed-order `.history`/`.commits`/`.chats` and dynamic `.files`/`.folders` — limits cap only non-open entries) and never dropped while `heldOrder` is active (pointer hover or keyboard focus in the sidebar), where unheld open entries insert immediately at the start of their group (or at their custom-group slot / top in `.entries` mode) without reshuffling held rows.
  2. `Sources/Pre/SidebarCloseUI.swift`: in `sidebarList(source:limitVisibleRows:)`, appends any open view/popup ID missing from `raw` (such as `.diff` or older commits resolved via `rawEntry(id:)`) and passes `openIDs` to `DynamicSidebarOrder.sorted`; `undoSidebarClose()` also promotes restored open views.
  3. `Sources/Pre/WorkspaceWindow.swift`: added `orderedOpenSidebarEntryIDs` and `ensureListedInSidebar(_:)` (unhides, records normalized `.file`/`.folder` in `recentFiles`, and sets `folders.is*Shown` for built-in dynamic entries); centralized `ensureListedInSidebar`, `sidebarActivity.record`, `intelligence.recordEntryOpened`, `intelligence.promoteOpened`, and `intelligence.scheduleSmartBoostIfNeeded` across `open(_:splitting:)`, `openFile`, `openFolder`, `drop`, `popupOpened`, `selectionChanged`, `focusView`, `expandPopup`, and `navigate`; guarded `SidebarColumn.displayedSelection` against transient `List` `nil` echoes while `area.focusedEntry != nil`.
  4. `Sources/EditorCore/MainAreaLayout.swift`, `Sources/EditorCore/SidebarClose.swift`, `Sources/Pre/WorkspaceWindow.swift`, `Sources/Pre/FileExplorer.swift`, `Sources/Pre/TasksUI.swift`: added `preserving` protection to `RecentFiles.record`/`insert` (and `SidebarClose.undo`) so open split views and pinned files/folders are never evicted past the 20-item `RecentFiles` cap, routed all recording through `recordRecent(_:)`, and added a `file:`/`folder:` fallback in `rawEntry(id:)` for protected entries.
  5. `Tests/EditorCoreTests/DynamicSidebarOrderTests.swift` & `Tests/EditorCoreTests/MainAreaLayoutTests.swift`: added `newlyOpenedFolderAppearsImmediatelyWhileSidebarIsHeld()`, `openEntriesAreExcludedFromLimits(mode:)`, and `recentFilesPreservesOpenAndPinnedEntriesPastLimit()`.
  6. `docs/help/01-workspaces.md`, `docs/help/06-settings.md`, `Sources/EditorCore/SettingsSchema.swift`: documented that entries open in a view or popup always appear and don't count toward sidebar visible-entry limits.
- **Verified** — `timeout 180 scripts/test.sh --filter "dynamicSidebarActivityAndCustomOrder|...|InterfaceIntelligenceTests|FolderEntryTests"` passed all 25 tests in 2 suites (0.010 s). Built `build/Pre.app` with `timeout 240 scripts/build-app.sh` and verified live on `/Users/ccui/Documents/pre` (3 folders already at limit): opening `DynamicSidebarOrder.swift` via `⌘L` then `File › Open Folder` (`EditorCore`) appeared immediately (0.1 s, before AFM3 debounce) at the top of the dynamic list with `sel=true`, filled folder icon, bold title, and native highlight pill (confirmed via cropped screenshot); with keyboard focus held in the sidebar (`heldSidebarOrder` active), selecting `build-app.sh` and running `File › Open Folder` immediately inserted `scripts [sel=true]` at the top of Folders while preserving held file order. Pre quit cleanly and verified exited (`! pgrep -x Pre`). Left uncommitted per AGENTS.md.
