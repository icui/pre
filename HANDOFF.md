# Implementation handoff

## Current state

- Steps 1–19d and **19c** are complete. Claude (`ClaudeSessionPool`), Codex (`codex app-server`), and Antigravity (`agy acp`) run as persistent processes (one per provider per window on `AgentConnection.swift`, or one per chat for Claude) with per-chat model/effort pickers, Settings defaults, Allow / Allow for Session / Deny approvals, expired-session recovery, and steering (Codex & Antigravity; Claude queues).
- **Unified Permission Manager + pure standard `SKILL.md` skills** (2026-11-29): replaced Chat Modes (`ChatProfile`/`ChatProfiles`/`ChatAutonomy`, `agent.chatMode`/`agent.chatModes`, and redundant `agent.claude.permissionMode`/`agent.codex.approvalPolicy`) with `AgentPermissionLevel` (`readOnly`, `ask`, `acceptEdits`, `auto`) and `AgentPermissionManager` (`Sources/EditorCore/AgentPermissions.swift`), `agent.permissionLevel` (default `"ask"`, `agentPolicy: .readOnly`), and the composer permission menu. Skills keep strictly standard `SKILL.md` frontmatter (`name` + `description` only, no `autonomy` hint), own all reusable instructions, attach/detach per chat via the composer `+` picker (`ChatContextPicker`) and removable `ChatSkillPill` pills, and are listed read-only in **Settings › Agents › Skills** (`AgentSkillsSection`) with distinct source badges (`Bundled`, `Global`, `.agents`, `.pre`; `.pre/skills` overrides `.agents/skills`), Open, Reload, and separate Global / `.agents/skills` / `.pre/skills` Open Folder buttons (opening in Pre's folder view). `ChatArchive` bumped to v4 (`permission` + `pinnedSkills`).
- Configurable per-provider idle timeout (2026-11-29): `agent.{claude,codex,antigravity}.idleTimeoutMinutes` (defaults: Claude **15 min**, Codex **0 / Off**, Antigravity **0 / Off**), wired into `ClaudeSessionPool`, `AgentConnection`, `AgentProviderDescriptor`, and Settings › Agents; updates live without interrupting running turns and resumes transparently on the next message.
- Codex/Antigravity connection is no longer replaced while a turn runs when only skill folders changed (`AgentLaunchSpec.ignoringSkillFolders`, `AgentConnection.hasTurns`); the new roots apply on the first send after it's idle. The other two 19c review items are also fixed: on-device skill selection skips unpinned skills when a Pre Help passage matches (name weight stays 4, so “Plan the release” still attaches `plan`), and `SyntaxPreferences` watches global `skills/` to trigger `reloadSkills()` in open windows.
- All provider/account calls, including login-status probes, need the human’s confirm button per AGENTS.md. Use fixture executables via `scripts/open-fixture-app.sh` for automated checks. Run `scripts/test.sh` with a timeout and filter. Test the bundle in `build/Pre.app` and quit it afterwards. Commit only on request.
- Order: **19e** suggested model per message → **19f** plan system (migrate `PLAN.md`/`DESIGN.md`/`HANDOFF.md`/`docs/archive/` losslessly) → **20** change review. Repo is `icui/pre` (origin, SSH).
- The three findings from the review of 8e91582 were rechecked in the working tree. The Codex Accept Edits wording is fixed (text only, mapping still `on-request`); Revise in Chat now keeps Read-only across a provider switch (`ChatSession.readOnlyChosen`); Auto now describes provider-specific access, including Codex Full Access.
- Review of 45306d6 found that Settings search skips Skills for the new folder keywords. See the review entry below.
- Recheck of d1b84ad and 538505b fixes: Find in Files menus corrected. Open split rows now survive recent-file trimming. Workspaces help explains the new counting rule, Settings help still omits it.
- **Next** — Start PLAN step **19e (suggested model per message)**: read `PLAN.md` row 19e, add `classifyRequest` (guided generation, greedy decoding) to the interface-intelligence protocol and a deterministic model-tier + effort-clamping table in `EditorCore` with fixture tests, run a `PRE_LIVE_AFM3=1` benchmark on ~10 recorded messages, and add the composer suggestion chip that applies only on click and drops stale results.

**Needs human check**
- Visual layout & interaction of the new composer permission menu, `+` picker Skills section, `ChatSkillPill` pills (composer + transcript), and **Settings › Agents** (**Permissions** + **Skills** sections, Idle Timeout steppers, and Antigravity / Codex reasoning effort rows) in `build/Pre.app`.
- Live CLI checks (need confirmation before calling CLIs): real `claude --plugin-dir` loading Pre's bundled `plan` plugin; real `codex app-server` `skills/extraRoots/set` + `SkillUserInput` on `turn/start`; Antigravity `mode = "plan"`/`"accept-edits"`/`"auto"` enforcement via `session/set_config_option` and mode restoration on Ask; Codex per-turn `sandboxPolicy` + `approvalPolicy` switching across permission levels on one thread; **Allow for Session** on Claude (`updatedPermissions`), Codex (`acceptForSession` / `scope: "session"`), and Antigravity; and fresh-session recovery on an expired CLI session.
- Codex on app-server: the signed-out failure (everything else checked live on 2026-11-27).
- The Antigravity picker shows only Gemini 4 Neon, Orchestrator (Neon) and Claude Opus 5.5, because `PreHiddenModels.antigravity` hides the other nine, including Antigravity Default. Confirm those switches are what you meant.
- Antigravity Sign In… (`agy acp --login`), Codex real sign-in, Claude real sign-in, Deny and permission switching.
- Prior UI checks carry forward for chat context and split placement, model picker feel, AFM3 ranking and preview, worktrees, terminal scrolling, keyboard input methods and appearance.

## Log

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

## Add Open Folder action across file and folder locations · 2026-11-29

- **Request** — Add **Open Folder** to relevant locations (e.g., file entries in the sidebar).
- **Changes** —
  1. `Sources/EditorCore/CommandRegistry.swift`, `Sources/Pre/CommandRouting.swift`, `Sources/Pre/WorkspaceCommands.swift`: added `EditorCommand.openContainingFolder` (`"Open Folder"`, File menu & `⌘L` / Keyboard Shortcuts) right above `Reveal in Finder`.
  2. `Sources/Pre/FileOperationsUI.swift` & `Sources/Pre/WorkspaceWindow.swift`: added `containingFolderTarget(for:)`, `canOpenContainingFolder(_:)`, `openContainingFolderTarget`, and `openContainingFolder(_:)` (opens the file's parent folder in Pre's folder view and selects the file, or opens a directory directly); updated `openFolder(_:)` to go through `open(entry)` so active popups (Find, Problems, Changes, Settings) dismiss and already-selected folders focus cleanly. Reverted the temporary `SmartEntry.folder` out-of-workspace `detail` change because `SmartEntrySidebar`'s `outsideLocation` already displays the full `~`-abbreviated path.
  3. Context menus: added **Open Folder** to sidebar file entries and **Open .pre Folder** to the sidebar main folder entry (`Sources/Pre/SmartEntrySidebar.swift`), nested file rows in `FileExplorer.swift`, file headers and match rows in `FindInFilesView.swift`, changed file rows in `GitWorkspace.swift`, problem rows and file headers in `TaskViews.swift`, and terminals in `TerminalController.swift`.
  4. Updated `Tests/EditorCoreTests/CommandRegistryTests.swift`, `docs/help/01-workspaces.md`, and `docs/help/04-terminal-and-tasks.md`.
- **Verified** — `timeout 180 scripts/test.sh --filter "CommandRegistryTests|FolderEntryTests"` built `EditorCore`, `EditorCoreTests`, and `Pre` cleanly and passed all 17 tests in 3 suites (0.006 s). Interactive context-menu and popup-dismissal behavior in `build/Pre.app` not exercised yet. Pre not running; left uncommitted per AGENTS.md.

## Review of 45306d6 · 2026-11-29

- Reviewed the last commit. In Settings, searching for `.agents` or `.pre` omits Skills because `matchCount(in:)` in `SettingsView.swift` still uses the old keywords. Traced in source, without a UI run.
- `timeout 180 scripts/test.sh --filter AgentSkillsTests` passed all 10 tests.

## Distinguish .agents and .pre skills in Settings · 2026-11-29

- **Request** — Distinguish skills from `.agents/skills` and `.pre/skills` in Settings › Agents › Skills, with `.pre/skills` taking higher priority.
- **Changes** —
  1. `Sources/EditorCore/AgentSkills.swift`: split `AgentSkill.Source.workspace` into `.agents` (`".agents"`) and `.pre` (`".pre"`), and updated `SkillCatalog.load` so `.pre/skills/` loads after `.agents/skills/` (precedence: bundled → global → `.agents/skills` → `.pre/skills`, keeping `.agents/skills` out of `hostRootFolders`).
  2. `Sources/Pre/SettingsView.swift`: updated `AgentSkillsSection` with source-badge tooltips, an `Open Folder` row offering separate `Global`, `.agents/skills`, and `.pre/skills` buttons that open each folder in Pre's folder view (dismissing the Settings popup and calling `PreFolder.prepare` for `.pre/skills`), updated footer copy, and shared `SettingsView.skillsSearchKeywords` across `agentsSections(filtering:)` and `matchCount(in:)` so searching `.agents` or `.pre` surfaces Skills.
  3. `Tests/EditorCoreTests/AgentSkillsTests.swift`, `docs/help/08-chats.md`, `.agents/skills/agent-sessions/SKILL.md`: updated precedence/display-name tests and docs.
- **Verified** — `timeout 180 scripts/test.sh --filter "AgentSkillsTests|FolderEntryTests"` built `EditorCore`, `EditorCoreTests`, and `Pre` cleanly and passed all 13 tests in 2 suites (0.041 s). UI layout in `build/Pre.app` not visually checked (covered under Needs human check). Pre not running; left uncommitted per AGENTS.md.

## Fix remaining 19c skill-selection and global-watch review items · 2026-11-29

- **Request** — Apply fixes for the two open 19c review items: on-device selector attaching `plan` on Ask questions mentioning `"plan"`, and open windows keeping stale global `SKILL.md` bodies until Reload.
- **Changes** —
  1. `Sources/EditorCore/AgentSkills.swift`: a name-weight drop from 4 to 3 was tried and reverted after review, because it stopped plain requests like “Plan the release” from attaching `plan`.
  2. `Sources/EditorCore/ChatAdapters.swift`: in `ChatPromptBuilder.instructions`, skip auto-selecting unpinned skills when `request.help != nil` (keeping any explicitly pinned skills intact).
  3. `Sources/Pre/SyntaxPreferences.swift` & `Sources/Pre/WorkspaceWindow.swift`: added `SyntaxPreferences.skills` (`~/Library/Application Support/Pre/skills`) and `globalSkillsChanged` on the existing `~/Library/Application Support/Pre` `FolderWatcher`, and subscribed `WorkspaceWindowModel` to call `reloadSkills()`.
  4. `Tests/EditorCoreTests/AgentSkillsTests.swift`: added `onDeviceSkillSelectionSkipsUnpinnedSkillsForHelpQuestions()`.
  5. `docs/help/08-chats.md`: global skills now reload automatically; Reload is for workspace skills.
- **Verified** — `timeout 180 scripts/test.sh --filter "AgentSkillsTests|AgentPermissionsTests"` built `EditorCore`, `EditorCoreTests`, and `Pre` cleanly and passed all 15 tests in 2 suites. Live FSEvents reload of global `SKILL.md` in an open window was verified by code inspection only (not exercised interactively in `build/Pre.app`). Left uncommitted per AGENTS.md.

## Recheck all three permission findings · 2026-11-29

Traced Codex Accept Edits and provider-specific Auto descriptions through the composer and empty chat, and followed Revise in Chat through explicit Read-only selection and provider switching. All three original scenarios are addressed in the working tree. `timeout 120 scripts/test.sh --filter AgentPermissionsTests` passed all five tests. Verification used source inspection and local tests.

## Describe Auto permissions per provider · 2026-11-29

Fixed review finding 2 in the composer, empty chat, Settings description, and chat Help. Codex uses the adapter’s configured sandbox for its description. Full Access explicitly includes edits outside the workspace. Claude and Antigravity describe their own approval rules.

Verified with `timeout 120 scripts/test.sh --filter codexAutoDescribesFullAccessInMenuAndChat` (one test passed) and `scripts/build-app.sh` (signed bundle built). No live provider or UI exercise.

## Keep a chosen Read-only across provider switches · 2026-11-29

- **Request** — Fix review finding 1: remember whether Read-only was chosen deliberately and keep it.
- **Changes** — `ChatSession.readOnlyChosen` (`Sources/EditorCore/ChatSessions.swift`, not archived; only matters before the first message) is set by `select(permission:)`; `select(provider:defaultPermission:)` no longer upgrades a chosen Read-only to the default level. `newChat` (`Sources/Pre/ChatsUI.swift`) marks an explicit Read-only, so Revise in Chat on On-Device → Claude stays Read-only. A Read-only forced by On-Device still adopts the default level.
- **Verified** — `timeout 300 scripts/test.sh --filter AgentPermissionsTests` passed (4 tests, new case added); `swift build` succeeded. Not checked in the app.

## Correct Codex Accept Edits wording · 2026-11-29

- **Request** — Fix review finding 2 by correcting the text, not the mapping.
- **Changes** — `AgentPermissionLevel.summary(on:)` (`Sources/EditorCore/AgentPermissions.swift`) says Codex Accept Edits runs sandboxed commands without asking; the composer permission menu and its tooltip (`Sources/Pre/ChatsUI.swift`) use it. Codex empty-state text (`AgentProviderDescriptor.swift`) and `docs/help/08-chats.md` updated to match.
- **Verified** — `timeout 300 swift build` succeeded. No tests run (text only); app not launched.

## Review of 8e91582 · 2026-11-29

Reviewed the permission and skill changes at the human’s request. Traced composer actions to provider requests and checked the installed policy description with `codex --help`. Accept Edits delegates command approval to Codex; Auto inherits Full Access when configured; switching from On-Device to a cloud provider can discard an explicit Read-only choice in Revise in Chat. Provider behavior was reviewed offline. No implementation changes.

## Replace Chat Modes with Permission Manager and pure standard skills · 2026-11-29

- **Request** — Replace Chat Modes with a unified permission manager and leave instructions purely to standard `SKILL.md` skills (Option 1: keep `SKILL.md` frontmatter strictly standard—`name` + `description` only, no `autonomy` hint).
- **Changes** —
  1. **Permission Manager** (`Sources/EditorCore/AgentPermissions.swift`, deleted `ChatProfiles.swift`): added `AgentPermissionLevel` (`readOnly`, `ask`, `acceptEdits`, `auto`) and `AgentPermissionManager` mapping each level to Claude (`--permission-mode` + `claudeReadOnlyDisallowedTools`), Codex (`sandbox` bounded by `agent.codex.sandbox` + `approvalPolicy`), and Antigravity ACP (`mode`: `"plan"` / `"default"` / `"accept-edits"` / `"auto"`).
  2. **Sessions, Archive, Adapters & Settings** (`Sources/EditorCore/ChatSessions.swift`, `ChatArchive.swift`, `ChatAdapters.swift`, `AgentSkills.swift`, `AgentModels.swift`, `AgentProviderDescriptor.swift`, `ClaudeChatAdapter.swift`, `CodexChatAdapter.swift`, `AntigravityChatAdapter.swift`, `SettingsSchema.swift`): replaced `profile` with `permission: AgentPermissionLevel` + `pinnedSkills: [String]` on `ChatSession`/`ChatDraft`/`ChatTurnRequest`/`ChatTurnControl` and `permission`/`skills` on `ChatMessage`; bumped `ChatArchive.version` to 4; simplified `AgentModelChoice.resolve(chat:setting:)`; replaced `agent.chatMode`, `agent.chatModes`, `agent.claude.permissionMode`, and `agent.codex.approvalPolicy` with `SettingKey.agentPermissionLevel` (`"agent.permissionLevel"`, default `"ask"`, `scope: .workspace`, `agentPolicy: .readOnly`); kept `agent.claude.interactiveApprovals` and `agent.codex.sandbox`.
  3. **UI** (`Sources/Pre/ChatsUI.swift`, `ChatContextPicker.swift`, `SettingsView.swift`, `PlanUI.swift`, `WorkspaceWindow.swift`): replaced the composer mode menu with a Permission menu (`Read-only`, `Ask`, `Accept Edits`, `Auto`); added a searchable **Skills** section to the `+` context picker and removable `ChatSkillPill` pills in the composer bar and sent messages; updated `PlanUI.revisePlanInChat()` to open a chat with `permission: .readOnly, skills: ["plan"]`; replaced Settings › Agents › Chat Modes with **Permissions** (`agent.permissionLevel`) and a read-only **Skills** section (`AgentSkillsSection` with source badges, Open for non-bundled skills, Reload, and Reveal Global/Workspace Skills Folder buttons).
  4. **Tests & Docs**: deleted `ChatProfilesTests.swift`, added `AgentPermissionsTests.swift`, updated `AgentSkillsTests.swift`, `ChatArchiveTests.swift`, `ChatSessionsTests.swift`, `ClaudeChatAdapterTests.swift`, `CodexChatAdapterTests.swift`, `AntigravityChatAdapterTests.swift`, `SettingsTests.swift`, `docs/help/08-chats.md`, and `.agents/skills/agent-sessions/SKILL.md`.
- **Verified** —
  - `timeout 180 swift build` succeeded cleanly (exit 0).
  - `timeout 180 scripts/test.sh --filter "AgentPermissionsTests|AgentSkillsTests|ChatArchiveTests|ChatSessionsTests|ClaudeChatAdapterTests|ClaudeSessionPoolTests|CodexChatAdapterTests|AntigravityChatAdapterTests|SettingsTests"` passed all **108 tests in 11 suites** (1.906 s).
  - `timeout 240 scripts/build-app.sh` built and signed `build/Pre.app` cleanly; `! pgrep -x Pre` confirmed Pre is not running.
  - Grep confirmed zero stale `ChatProfile` / `ChatAutonomy` / `agent.chatMode` / `agent.claude.permissionMode` / `agent.codex.approvalPolicy` references in `Sources/`, `Tests/`, and `docs/help/`. No real agent CLI was started. Left uncommitted per AGENTS.md.
- **Note** — The new composer permission menu, `+` Skills picker, skill pills, and Settings › Agents › Permissions/Skills UI were built into `build/Pre.app` but not interactively exercised or screenshot-checked in this pass; listed under Needs human check.

## Remove legacy chat-profile migrations and rename to agent.chatMode(s) · 2026-11-29

- **Request** — Remove all three legacy chat-profile leftovers: instruction-only `extractedSkills` conversion, pre-18d migrations (`migratedName` and provider-based autonomy inference), and rename `agent.chatProfile` / `agent.chatProfiles` to `agent.chatMode` / `agent.chatModes`.
- **Changes** —
  1. `Sources/EditorCore/ChatProfiles.swift` & `AgentSkills.swift`: removed `isInstructionOnlySkill`, `asSkill()`, `migratedName`, `extractedSkills`, `AgentSkill.Source.profile`, and `SkillCatalog.load(..., extraSkills:)`. Built-in mode overrides without explicit `"autonomy"` now inherit `base.autonomy`; custom entries default to `.readOnly`. Error messages reference `agent.chatModes[...]`.
  2. `Sources/EditorCore/SettingsSchema.swift`, `ClaudeChatAdapter.swift`, `ChatSessions.swift`, `Sources/Pre/WorkspaceWindow.swift`, `ChatsUI.swift`, `SettingsView.swift`: renamed `SettingKey.agentChatProfile` → `.agentChatMode` (`"agent.chatMode"`) and `"agent.chatProfiles"` → `"agent.chatModes"`, removed `ChatProfile.migratedName` calls and the extracted-skills UI/preservation plumbing in Settings › Agents.
  3. Updated tests (`AgentSkillsTests.swift`, `ChatProfilesTests.swift`, `ClaudeChatAdapterTests.swift`), removed the migration row from `docs/TEMPORARY.md`, and updated `docs/help/08-chats.md` and `.agents/skills/agent-sessions/SKILL.md`.
- **Verified** — `timeout 180 swift build` succeeded cleanly. `timeout 180 scripts/test.sh --filter "ChatProfilesTests|AgentSkillsTests|ChatSessionsTests|ClaudeChatAdapterTests|SettingsTests"` passed all **64 tests in 7 suites** (0.347 s). Grep confirmed zero stale `extractedSkills` / `isInstructionOnlySkill` / `migratedName` / `agentChatProfile` / `agent.chatProfile` references in `Sources/`, `Tests/`, `docs/help/`, `docs/TEMPORARY.md`, and `.agents/`. No real agent CLI was started; `Pre` was not running. Left uncommitted per AGENTS.md.

## Keep busy agent process on a skill-folder change · 2026-11-29

- **Request** — Fix review finding: creating `.pre/skills` or the global skills folder while a Codex reply runs, then sending in another Codex chat, cancelled the running reply.
- **Changes** — `Sources/Pre/ChatsUI.swift` `agentConnection(_:in:)` reuses the existing connection when it has turns and the spec differs only in `skillFolders`; `Sources/EditorCore/AgentConnection.swift` adds `AgentLaunchSpec.ignoringSkillFolders` and `AgentConnection.hasTurns`.
- **Verified** — `timeout 300 swift build` succeeded. Not exercised in the bundled app or by tests (the replacement logic is in the app target). Pre not running.

## Review of fix for finding 1

Traced the working-tree diff with `git diff -- Sources/EditorCore/AgentConnection.swift Sources/Pre/ChatsUI.swift`. A second send reuses the busy connection when only skill roots differ. The next send after all turns finish adopts the new roots. Source review only.

## Review of steps 19c and idle timeout

- Reviewed commits `3359be3` and `4d6c05b` on request. The on-device selector adds Plan formatting to Ask questions mentioning “plan”. Adding the first workspace host skill folder can interrupt a running Codex chat when another chat sends. Open windows keep stale global skill bodies after editing a global SKILL.md.
- Verified the first case with a Swift probe linked against EditorCore: `SkillCatalog.bundled.selectForOnDevice(message: "What does Save Plan do?", pinned: [], tokenBudget: 800)` returned `plan` in relevant skills. Traced connection replacement in ChatsUI.swift and global file observation in SettingsManager.swift. Review only, no implementation changes.

## Configurable agent idle timeout · 2026-11-29

- **Request** — Commit step 19c first (`3359be3`), then add a configurable idle timeout defaulting to 15 minutes for Claude and Off for Codex and Antigravity.
- **Changes** —
  1. `Sources/EditorCore/SettingsSchema.swift` & `AgentProviderDescriptor.swift`: added global integer settings `agent.claude.idleTimeoutMinutes` (default `15`), `agent.codex.idleTimeoutMinutes` (default `0`), and `agent.antigravity.idleTimeoutMinutes` (default `0`), plus `idleTimeoutSettingKey` and `defaultIdleTimeoutMinutes` on `AgentProviderDescriptor`.
  2. `Sources/EditorCore/AgentConnection.swift` & `ClaudeSessionPool.swift`: added `idleTimeout: TimeInterval?` and `AgentProcessConnection.updateIdleTimeout(_:)` backed by cancellable `DispatchWorkItem`s (`idleToken`-guarded). Idle processes stop cleanly and resume transparently by saved session ID on the next message; updating the setting reschedules or cancels idle timers immediately without interrupting active turns.
  3. `Sources/Pre/ChatsUI.swift`, `WorkspaceWindow.swift`, `SettingsView.swift`: wired `agentIdleTimeout(for:)` into connection creation and `reloadSettings()`, and added Idle Timeout steppers (`0...1440`, step 5, `"Off"` at 0) to Claude Code, Codex, and Antigravity sections in Settings › Agents.
  4. Updated `docs/help/08-chats.md` and `.agents/skills/agent-sessions/SKILL.md`.
- **Verified** — `timeout 180 swift build` succeeded cleanly. `timeout 180 scripts/test.sh --filter "ClaudeSessionPoolTests|AgentConnectionTests|AgentSkillsTests|CodexChatAdapterTests|SettingsTests"` passed all **62 tests in 5 suites** (1.896 s), including new tests `idleTimeoutStopsIdleProcessAndNextTurnResumes` and `disablingIdleTimeoutKeepsIdleProcessAlive`/`disablingIdleTimeoutKeepsSharedProcessAlive` in `ClaudeSessionPoolTests` and `AgentConnectionTests`, plus default/descriptor checks in `AgentSkillsTests`. No real agent CLI was started; `Pre` was not running.
- **Note** — Settings › Agents stepper row layout wasn't visually inspected in `build/Pre.app` yet; listed under Needs human check. Left uncommitted per AGENTS.md (commit only when asked).

## Skills behind modes and provider descriptor (step 19c) · 2026-11-29

- **Request** — Proceed implementing PLAN step 19c (skills behind modes + unified `AgentProviderDescriptor`).
- **Changes** —
  1. **Offline CLI discovery** (`.agents/skills/agent-sessions/SKILL.md`): checked `claude --help` / `claude plugin validate --help` (uses `--plugin-dir <path>` with `.claude-plugin/plugin.json` + `<skill>/SKILL.md`), `codex app-server generate-json-schema` (`skills/extraRoots/set` with `extraRoots: [String]` plus `SkillUserInput` `{"type":"skill","name":...,"path":...}` on `turn/start`), and `agy --help` / `agy help acp` (no host-folder flag/method; falls back to prompt text).
  2. **Bundled skills** (`docs/skills/.claude-plugin/plugin.json`, `docs/skills/plan/SKILL.md`, `scripts/build-app.sh`): moved built-in Plan mode instructions into `docs/skills/plan/SKILL.md` (validated offline with `claude plugin validate --json docs/skills` → `success: true`, `provides.skills: ["pre:plan"]`) and copied `docs/skills` into `build/Pre.app/Contents/Resources/Skills`.
  3. **Skill catalog & on-device selection** (`Sources/EditorCore/AgentSkills.swift`, `Sources/EditorCore/ChatAdapters.swift`, `Sources/Pre/WorkspaceWindow.swift`): added `AgentSkill` (YAML frontmatter + Markdown body parser) and `SkillCatalog` (loads bundled, `~/Library/Application Support/Pre/skills`, extracted profile skills, and workspace `.pre/skills` + `.agents/skills` in increasing precedence; reloads on settings/watcher changes). Added `SkillCatalog.selectForOnDevice(message:pinned:tokenBudget:)` (pinned first with truncation guard, then relevance-scored unpinned skills like `HelpContextSelector`) and wired `ChatPromptBuilder.instructions` + `OnDeviceChatAdapter` to use it.
  4. **Modes & skill extraction** (`Sources/EditorCore/ChatProfiles.swift`, `Sources/EditorCore/SettingsSchema.swift`, `Sources/Pre/SettingsView.swift`): added `ChatProfile.skills: [String]`, set `ChatProfile.plan` to pin `["plan"]` with empty inline `instructions`, inherited built-in `skills`/`summary` on built-in overrides, converted instruction-only custom `agent.chatProfiles` entries into `ChatProfiles.extractedSkills`, and updated Settings › Agents to **Chat Modes** (`Ask`, `Plan`, `Code`) with a Pinned skills field and extracted-skills list.
  5. **Per-provider skill delivery & `AgentProviderDescriptor`** (`Sources/EditorCore/AgentProviderDescriptor.swift`, `AgentEvents.swift`, `ChatSessions.swift`, `AgentModels.swift`, `AgentConnection.swift`, `ClaudeEventParser.swift`, `ClaudeChatAdapter.swift`, `CodexEventParser.swift`, `CodexAppServerClient.swift`, `CodexChatAdapter.swift`, `AntigravityChatAdapter.swift`, `Sources/Pre/AppEnvironmentStore.swift`, `Sources/Pre/ChatsUI.swift`): centralized provider names, settings keys, default executables, launch specs, skill delivery modes, built-in models/effort, sign-in/auth commands, missing-executable messages, and permissions summaries into `AgentProviderDescriptor`, replacing per-provider `switch` branches across `EditorCore` and `Pre`. Wired Claude `--plugin-dir`, Codex `afterInitialize` `skills/extraRoots/set` (id `0`, guarded in `AgentConnection.route`) + `SkillUserInput`, and Antigravity prompt injection. Updated `docs/help/08-chats.md` and `fake-codex-server.sh`.
- **Verified** —
  - `timeout 180 scripts/test.sh --filter "AgentSkillsTests|ChatProfilesTests|ChatSessionsTests|AgentEventModelTests|AgentConnectionTests|ClaudeChatAdapterTests|ClaudeSessionPoolTests|CodexChatAdapterTests|AntigravityChatAdapterTests"`: all **118 tests in 11 suites passed** (1.901 s), including 9 new tests in `AgentSkillsTests` (also caught and fixed a bug in `ChatPromptBuilder.instructions` where non-nil `pinnedSkills` skipped on-device relevance selection).
  - `timeout 240 scripts/build-app.sh` succeeded; verified `build/Pre.app/Contents/Resources/Skills/{plan/SKILL.md,.claude-plugin/plugin.json}` and `codesign --verify --strict build/Pre.app`.
  - Bundled fixture app checks via `scripts/open-fixture-app.sh` with workspace `/tmp/pre-19c-check/ws` (containing `.pre/skills/local-note/SKILL.md`):
    - On-device AFM3 in Plan mode loaded bundled `plan/SKILL.md` and returned a plan parsed by `ProjectPlan.parse` (`2 steps · no blockers`).
    - Fake Claude received `--plugin-dir /Users/ccui/Documents/pre/build/Pre.app/Contents/Resources/Skills` plus the inherited `plan` skill instructions.
    - Fake Codex received `skills/extraRoots/set` with `[".../build/Pre.app/Contents/Resources/Skills", "/tmp/pre-19c-check/ws/.pre/skills"]` and `turn/start` `input` containing `{"type":"skill","name":"plan","path":".../build/Pre.app/Contents/Resources/Skills/plan/SKILL.md"}`.
    - Fake Antigravity received `session/set_config_option` `mode = "plan"` and the bundled `plan` skill text in `session/prompt`.
  - Quit Pre and verified `pgrep -x Pre` and `pgrep -fl 'fake-(claude|codex|agy)'` returned nothing. No real cloud agent CLIs were started.
- **Note** — Settings › Agents › Chat Modes UI compiled cleanly and was wired to `ChatProfiles`/`extractedSkills`, but its visual layout wasn't inspected via screenshot; listed under Needs human check along with live `claude --plugin-dir` and `codex skills/extraRoots/set` checks. Raised the idle-process timeout discussion (Zed vs VS Code) with the human before step 20.

## Add PLAN step 19f (plan system) · 2026-11-29

- **Request** — Before step 20, add a step to examine the plan system and make it more feature-complete, consistent and compatible, so `DESIGN.md`, `PLAN.md` and the archived history migrate seamlessly into it.
- **Changes** — `PLAN.md`: new row 19f after 19e (19e now says Next step 19f). It lists the gaps found in `Sources/EditorCore/ProjectPlan.swift` (title-as-ID, label-only parsing, three statuses, whole-file rewrite, `.pre/plan.md` only) and asks for an agreed gap list before building. HANDOFF Current state order updated.
- **Verified** — Docs only; no build or tests needed.

## Restore FIFO steering guard and Claude approval check · 2026-11-29

- **Request** — After resetting to 038b8d6 and re-applying real fixes (`4528c86`), check whether any dropped change from `backup/before-reset-05ce102` is worth adding back, then apply it.
- **Changes** —
  1. `Sources/Pre/ChatsUI.swift`: require `queue.isEmpty` in `sendChat` and `willSteerChat` so a message sent mid-reply doesn't steer ahead of already-queued follow-ups.
  2. `Sources/EditorCore/ClaudeSessionPool.swift`: reject `answer(_:_:_:)` when the approval ID isn't pending (or `.approveForSession` has no session grant) and use `openApprovals.updateValue(..., forKey:)` explicitly.
- **Verified** — `timeout 180 swift build` succeeded; `timeout 180 scripts/test.sh --filter 'ClaudeSessionPoolTests'` passed all 13 tests in 1 suite. No provider calls; `pgrep -x Pre` confirmed Pre is not running.

## Reset to 038b8d6 and re-apply the fixes that matter · 2026-11-29

- **Request** — Chat review fixes had become a loop. Reset to 038b8d6 and re-apply only the fixes from the discarded commits (96c7d72, 8cc50bc, f3d0cef/05ce102) that address real issues. Also add a rule that reviews raise only issues that matter.
- **Changes** — `git reset --hard 038b8d6`. The old head is on `backup/before-reset-05ce102`. Re-applied:
  1. Antigravity Ask/Plan withholds the prompt unless the mode reply's `configOptions` confirm `plan`, and declines every permission request except `read`/`search`/`think` (`AntigravityChatAdapter.swift`). The fake ACP server now echoes `configOptions` like real agy.
  2. A resumed ACP session doesn't record its current mode or model as defaults, so Ask → relaunch → Code leaves Plan.
  3. `ChatDraft.profile`: a queued or steered message keeps the profile selected when it was sent. `ChatTurnControl` holds the profile (`ChatSessions.swift`, `ChatAdapters.swift`, `ChatsUI.swift`).
  4. Claude Allow for Session only for session-scoped Accept Edits suggestions (`ClaudeControlCodec.sessionPermissions`).
  5. `cancelGrace` only on ACP, so a Codex turn stopped before its turnId arrives can't overlap the next turn (`AgentConnection.swift`).
  6. Codex sandbox fallback for an unrecognized setting is read-only.
  - Dropped: interrupted-session tracking, guessed ACP error codes and auth wording, the retry guard and its reworks, persisted Antigravity defaults and the legacy probe, Codex defaults only from `thread/start`, the Codex catalog cache reset, the queue-before-steer check, the `resolvedChatProfile` refactor and the unnamed-tool fallback.
  - Added AGENTS.md › Reviews and bug fixes. Updated chat help and the agent-sessions skill.
- **Verified** — `timeout 300 swift build` succeeded. `timeout 300 scripts/test.sh --filter 'ChatSessionsTests|AgentConnectionTests|AntigravityChatAdapterTests|ClaudeChatAdapterTests|ClaudeSessionPoolTests|CodexChatAdapterTests'` passed 84 tests in 8 suites. New tests: `unconfirmedPlanWithholdsPrompt`, `resumedSessionDoesNotRecordPlanAsDefault`, `queuedProfileSurvivesComposerChange`, `mixedPermissionDestinationsDisableSessionGrant`. The bundled app wasn't rebuilt or exercised. No provider calls.

## Pre-19c integration review fixes (Claude, Codex, Antigravity) · 2026-11-28

- **Request** — Review the plan and integration status of Claude, Codex, and Antigravity before step 19c, list problems and suggestions, then `fix all`.
- **Changes** — Fixed all 13 review findings plus one stale test assertion across `EditorCore`, `Pre`, fixtures, tests, help docs, and the `agent-sessions` skill:
  1. **Antigravity read-only & config defaults** (`AntigravityChatAdapter.swift`, `AgentConnection.swift`): tracked `SessionState` (`defaultModel`/`defaultEffort`/`defaultMode` and current values) across open-session turns; read-only profiles send `session/set_config_option` `mode = "plan"`, edit profiles restore `defaultMode`/`"default"`, and switching model/effort back to Default restores the session's initial defaults.
  2. **Codex per-turn sandbox/approval & default revert** (`CodexAppServerClient.swift`, `CodexEventParser.swift`, `ChatsUI.swift`): `turn/start` always sends `approvalPolicy` and `sandboxPolicy` (`{"type":"readOnly"|"workspaceWrite"|"dangerFullAccess"}`), so Ask/Plan/Code switches keep the same thread; `SessionState` restores known `defaultModel`/`defaultEffort` or reopens via `shouldReopenSession(state:)` when reverting an unknown default; fixed fallback sandbox `.readOnly` → `.workspaceWrite`; fixed `ChatSession.==` to compare `codexSandbox`.
  3. **Mid-turn profile switch queues instead of steering** (`ChatAdapters.swift`, `AgentEvents.swift`, `ChatsUI.swift`): added `AgentProvider.supportsSteering` and `ChatTurnControl.profileName`; `willSteerChat(_:)` queues when the chat's active profile differs from the running turn's profile, and composer placeholder/actions match.
  4. **Settings parity & tool refresh** (`SettingsSchema.swift`, `SettingsView.swift`, `AppEnvironmentStore.swift`, `CodexChatAdapter.swift`, `AntigravityChatAdapter.swift`, `ChatsUI.swift`): added `agent.codex.effort`, `agent.antigravity.model`, and `agent.antigravity.effort` settings and Settings UI (including an Antigravity section); `AppEnvironmentStore` refreshes tools when `agent.antigravity.binary` changes; `ChatProfileRow` effort choices now match the profile's provider (`AgentModelOption.effortLevels(for:)`).
  5. **Allow for Session & Claude `updatedPermissions`** (`ClaudeEventParser.swift`, `ClaudeSessionPool.swift`, `CodexEventParser.swift`, `ChatsUI.swift`): set Claude `allowsSessionGrant` from non-empty `permission_suggestions` and echo them as `updatedPermissions` on `.approveForSession`; tightened Codex `hasSessionDecision` to plain `"acceptForSession"` (not `acceptWithExecpolicyAmendment`); added **Allow for Session** button to approval cards when `request.allowsSessionGrant` is true.
  6. **Session cleanup, cancel grace, and expired-session recovery** (`AgentConnection.swift`, `AgentEvents.swift`, `ClaudeEventParser.swift`, `CodexEventParser.swift`, `AntigravityChatAdapter.swift`, `ChatsUI.swift`): added `AgentConnection.cancelGrace` (5 s) to drop stuck detached turns and unblock follow-ups; added `close(session:)` on `AgentProcessConnection` called from `finishChat`/`removeChat`; added `AgentFailureKind.sessionNotFound` and one automatic fresh-session retry with pre-turn transcript in `startChatTurn`; tightened `AntigravityACPClient.failure(_:)` so generic `-32000` and `"author"` don't misclassify as `.missingLogin`.
  7. **Polish & dedup** (`AgentStreamParser.swift`, `AgentEvents.swift`, `ClaudeChatAdapter.swift`, `CodexEventParser.swift`, `ChatsUI.swift`): shared `AgentJSON.JSONID`, `.withoutEscapingSlashes` in `AgentJSON.encodeLine`, `AgentEvent.relativized(to:)` (including `.toolUpdated` and `approvalRequested.detail`), and `AgentEvent.mappingMissingExecutable`; polished Codex app-server approval tool names (`Command`/`Edit`/`Permissions`); removed dead code in `ClaudeChatAdapter`/`AntigravityChatAdapter`; fixed `AgentModelStore.refreshCodexCatalog` not to wipe cache on nil and scoped picker refresh to Codex or selectable-provider chats; filtered hidden models before appending `current` in `ChatModelPopover`.
  8. **Tests & docs**: updated `fake-agy-server.sh` (`session/set_config_option`, `stuck` cancel), fixed stale `"codex"` unknown-provider assertion in `ChatProfilesTests.swift` (which had caused an `Index out of range` trap), added targeted tests across 7 test files, and updated `docs/help/08-chats.md` and `.agents/skills/agent-sessions/SKILL.md`.
- **Verified** — `swift build` succeeded cleanly (exit 0). `timeout 120 scripts/test.sh --filter "AgentEventModelTests|AgentConnectionTests|AntigravityChatAdapterTests|CodexChatAdapterTests|ClaudeChatAdapterTests|ClaudeSessionPoolTests|ChatSessionsTests|ChatProfilesTests|SettingsTests"` passed all **117 tests in 11 suites** (1.914 s). No real agent CLI was started; `pgrep -x Pre` confirmed Pre is not running.
- **Note** — App UI changes (Allow for Session button, Settings › Agents Antigravity section & Codex effort picker, composer switching to Queue on mid-turn profile change) compiled cleanly but were not interactively exercised in `build/Pre.app` in this pass; live protocol checks for `mode = "plan"`, `sandboxPolicy` switching, and `updatedPermissions` remain for human confirmation.
