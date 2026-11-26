# Implementation handoff

## Current state

About 3 KB: what the next agent needs today. Durable findings go in `.agents/skills`, decided design in DESIGN.md, history in the log and `docs/archive/HANDOFF.md`.

- **Done** — Steps 1–18 complete. Step 18 + 18c (model picker with an effort slider; profile `model`/`effort` defaults): `ClaudeChatAdapter` (host approvals via `--permission-prompt-tool stdio` over a kept-open stdin, Allow/Deny card, `--resume` from the saved `agentSessionID` (archive v3), Sign In / missing-binary rows). Live-verified on 2026-11-26 (approve edit, resume); fixtures `claude-live-*`. Step 18d done (profiles independent of provider). Then `19` Codex → `19b` Antigravity → `20` Orchestration. Repo `icui/pre` (`origin`, SSH).
- **AFM3 (Step 16)** — `InterfaceIntelligence.swift`, `AFM3Intelligence.swift` (curated / AFM3 / fixture providers). Surfaces: sidebar smart boost (deferred while `heldSidebarOrder != nil`), unified-input Intent Preview (Tab or 180 ms auto-trigger `intelligence.intentAutoTrigger`, confirm before acting), Find in Files proposals + bounded reordering. Details in the interface-intelligence skill.
- **Terminal, Tasks & Worktrees (13–15)** — Vendored SwiftTerm (`Vendor/SwiftTerm`); terminals ⌘J/⌃`; tasks `.pre/tasks.json` + global, Problems ⇧⌘M; right-click menu in terminal and task views (`PreTerminalView.menu(for:)`); terminal/task selections suggest `.selection` chat pills; Worktrees entry (`WorkspaceRegistry` one window per main folder).
- **Command search** — ⌘L enumerates available `EditorCommand` cases and merges native menu actions. Ordinary window menu items use `windowCommandButton`.
- **Projects** — Finder drops on the app icon open workspace folders. Drops on a window and File › Open… (⌘O) open internal or external files and folders as entries in the current window. Single-click opens files in all four explorer modes. File and folder drags accept sidebar insertion slots for pinning and the entire dynamic section for a temporary first position. Folders open as dynamic **Folder** entries (`.folder`, 3 visible by default via `sidebar.visibleRecentFolders`) by drag, right-click › Open, or ⌘L `path/`.
- **Help** — In-window `UserGuide` entry from bundled `docs/help/` (copied to `Help/`); update the matching topic with user-facing changes. Chats get passages via `HelpContextSelector`.
- **Chat context** — Other open panes and popups suggest context automatically. Editor selection or buffer text, Find, Problems, Plan and output views contribute snapshots. Other views contribute their titles. Click a context pill to toggle its pin (archive v2). Unpinned pills have a light fill and dashed border. A pinned excerpt and a different live selection in the same file can appear together. The × dismisses the suggestion until its source view reopens. Manual context from **+**, Add to Chat, Use Again and explicit New Chat actions starts pinned. Unpin it to keep it for the next message. Optional semantic suggestions remain in PLAN step 25.
- **Chats (Step 17 part 1)** — `ChatSessions.swift` (`ChatSession`/`ChatSessions`, badge mapping, queue, `ChatSegment` fences), `ChatAdapters.swift` (`ChatAdapter`, `FixtureChatAdapter`, `OnDeviceChatAdapter` streaming snapshots→deltas, `ChatPromptBuilder` bounded to `contextSize` − 1024 reply tokens, ¼ reserved for history), `HelpContext.swift` (`HelpContextSelector`: needs a title/heading word hit and score ≥ 4). App: `ChatsUI.swift`; sidebar **Chat** launcher (shown while no chat is active, like Terminal), File › New Chat ⌘K (global scope; terminal ⌘K stays Clear Screen); chats open split right of a focused file (`DefaultLocation`). Profiles (`ChatProfiles.swift`): built-in Ask/Plan/Fixture + `agent.chatProfiles` (objectList, workspace scope; same name replaces a built-in), default `agent.chatProfile`; composer menu switches profile (same provider only after the first message); Plan profile replies are saved by `ProjectPlan` to `.pre/plan.md` (Plan entry, `PlanUI.swift`). Chats persist per folder in `.pre/chats/<n>.json` (`ChatArchive.swift`). × / ⌘W ends or resets what a view shows (`ViewCloseAction`; asks only for running or unsaved work); − minimizes; popups only dismiss.
- **Next** — PLAN step 19 (Codex adapter): add `ChatProvider.codex` (no new profile: it joins the model button via `AgentModelOption.builtInModels`/a reported list) and a `CodexChatAdapter` mirroring `ClaudeChatAdapter`; map `ChatAutonomy.readOnly` to `--sandbox read-only` and edits to `agent.codex.sandbox`. CLI details are in the agent-sessions skill. Start with a `fake-codex.sh` replaying the `codex-*` fixtures. Works when `scripts/test.sh --filter CodexChatAdapterTests` replays `codex-start-edit` + `codex-resume` into a transcript and the app shows Sign In for `codex-missing-login`. Live runs need a confirm button first.
- **Temporary items** — `docs/TEMPORARY.md` lists prototype menus, the Fixture chat profile (kept for now, human 2026-11-25), debug/test defaults and migration code; AGENTS.md requires adding new ones there.
- **Policies & Toolchain** — Never start a real `claude`/`codex`/Antigravity run that talks to the provider (prompts, sign-in, login-status probes) without a confirm button to the human first, and keep such calls as few as possible. Local `--version`/`--help`/offline schema commands are fine (AGENTS.md › Agent CLIs; human 2026-11-26). On-device AFM3 is fine. Keep builds in `build/Pre.app`; quit Pre before `open build/Pre.app` and at task end. Numbers before pictures, cropped captures, max 3 visual rounds. Never leave visible empty gaps between controls. Sidebar icons gray; color = state; springs bounce 0; unified 3-level `PaneSurfaces.swift`; bundle ID `dev.ccui.pre`, `"Pre Local Signing"`, target macOS 26; macOS 27.2.1, CLT, Swift 6.4.2, SDK 27.2 (no `@State`, `@Entry`, `#Preview`, SwiftPM plugins, or Metal).

**Needs human check (carried forward; details in log)**
- Step 18d: model popover with provider sections (On-Device / Claude Code / Prototype), profile menu graying out Code in an on-device chat, Settings › Chat Profiles autonomy and suggested-provider pickers; a live Plan reply on Claude and an Ask → Code switch mid-chat.
- Step 18c: model popover look and feel (slider stops, light mode), Settings › Chat Profiles default model/effort fields.
- Step 18: a real `claude auth login` from **Sign In…**, then sending again; Deny on a real prompt; the "Claude Code not found" row with a bad `agent.claude.binary`; the approval card look in light mode.
- Step 17 profiles: Settings › Agents › Chat Profiles Add Profile / Customize / edit fields / remove (writes `agent.chatProfiles`); a custom profile's instructions changing an on-device reply.
- Step 17 part 1: chat view light/dark look, streaming scroll feel, New Chat with Selection pill (`Math.swift:1–3`) from a real editor selection, swipe-left on chat rows.
- Step 16 (AFM3): light/dark polish of Intent Preview, Settings `PreSettingProposalBanner`, Find `PreFindProposalBanner` & `Relevance` toggle/reasons; sidebar hover deferral feel.
- Steps 10–15: light/dark unified pane surfaces & lighter inputs, Worktrees/Merge/Cherry-Pick, swipe/hover feel, slim terminal scroller, IME/dead keys, real remotes, disk sync with agents/Git.

## Log

## Step 18d: profiles independent of provider · 2026-11-26

- **Human request** — Proceed with 18d (modes independent of provider; mode keeps its own composer button).
- **Changes** — `ChatProfiles.swift`: `ChatAutonomy` (`readOnly`/`edits`), `ChatProfile.provider` optional (a suggestion), `unavailableReason(on:)`, built-ins Ask/Plan (read only) and Code (edits, suggests Claude); Fixture and Claude profiles removed; `ChatProfiles.provider(for:preferred:onDeviceAvailable:)` from `agent.defaultProvider` (now onDevice/claude, default onDevice); old entries without `autonomy` get edits only when they name a CLI. `ChatSession.select(_:)` works on any message, `select(provider:profiles:)` only before the first; `ChatProvider.canEdit`; `migratedName` (Claude→Code, Fixture→Ask). Claude: read-only → `--permission-mode plan --disallowedTools Edit,Write,NotebookEdit,Bash,ExitPlanMode`; a resumed turn restates instructions after a profile switch. App: model button for every provider with provider sections (locked after the first message), profile menu lists all profiles and disables ones the provider can't honor, empty state shows plan mode for read-only, Settings editor gets Autonomy and Suggested provider pickers. Help `08-chats.md`, TEMPORARY (Fixture provider, migration), agent-sessions skill.
- **Verified** — `timeout 300 scripts/test.sh --filter "ChatProfilesTests|ClaudeChatAdapterTests|ChatArchiveTests|ChatSession|SettingsTests"`: all passed (new: read-only args, instruction restatement, migration, provider lock). In `build/Pre.app -PreSettingsPath /tmp/pre-18d/settings.json` (fake-claude binary, `agent.chatProfile` Plan, `agent.defaultProvider` claude) on `/tmp/pre-18d/ws`: ⌘K + send launched the fake CLI with `--permission-mode plan --disallowedTools Edit,Write,NotebookEdit,Bash,ExitPlanMode`; the chat saved `provider: claude, profile: Plan`. The model popover showed On-Device and Claude Code sections; clicking On-Device changed the button to On-Device, kept Plan and removed the effort slider.
- **Untested** — Live Claude in plan mode (whether Claude still answers well with Bash off), the Ask → Code switch in the app, Settings editor UI, and on-device Plan replies after the change.
- **Next** — Step 19 per Current state.

## Plan: modes independent of provider, skills later · 2026-11-26

- **Human request** — Make profiles independent of the model provider (Ask and Plan on both AFM and Claude), and eventually back modes with skills.
- **Changes** — PLAN.md: new step 18d (split profile into mode + model button, built-in Ask/Plan/Code, migration of `agent.chatProfiles`) and step 19c (bundled skills behind modes). DESIGN.md: Profiles → Modes and Models. No code changes.
- **Note** — The mode keeps its own composer button, not a row in the model popover: it sets autonomy, which must stay visible, and changes more often than the model (human agreed). Skills don't replace modes: autonomy must be enforced by Pre through provider permission flags, and Plan's output must stay parseable, so modes pin skills rather than relying on the model to load them.
- **Next** — Step 18d per Current state.

## Chat profile editor: Edit, Cancel and Save · 2026-11-26

- **Request** — "There is no confirm or cancel button in chat profile editing interface"; after a first Save/Revert attempt: "no way to dismiss or exit edit mode and just get stuck forever."
- **Changes** — `ChatProfilesSection` in `Sources/Pre/SettingsView.swift`: custom profiles show as rows (name, provider · summary) with **Edit** and remove. Edit opens `ChatProfileEditor` with **Cancel** and **Save**, which both close it. Only one form is open at a time (`ChatProfileEditing.target`); other rows' buttons are disabled meanwhile. **Customize** and **Add Profile** open the same form and write only on Save. Before this change, every custom profile was always an open form that saved itself 500 ms after each edit. Save with no changes simply closes the form. Return in the name field saves. Help: `docs/help/08-chats.md`.
- **Verified** — In `build/Pre.app` (⌘,, then `swift scripts/ax-press.swift Agents`): four rows showed Edit + Remove. Edit showed Cancel/Save with the other buttons disabled; Cancel brought the rows back. Edit → Save with no changes closed the form. Add Profile → form (screenshot `build/screenshots/profile-form.png`) → Cancel. The global `settings.json` md5 stayed the same throughout. Quit Pre.
- **Note** — Escape closes the whole Settings popup and drops an open form without writing, so Cancel/Save have no keyboard shortcuts. `@State` doesn't compile with the CLT (see the native-editor toolchain reference), so drafts use `@StateObject`.
- **Needs human check** — Editing a field and clicking Save writes the change, including a rename. Not run, to avoid touching your real settings.
- **Next** — Step 19 per Current state.

## Composer order: + before the field, model before profile · 2026-11-26

- **Request** — Never leave empty space in the UI. The fixed-width model button left a gap before the profile menu. Move + to the left of the input and swap the model and profile.
- **Changes** — `ChatView` (`Sources/Pre/ChatsUI.swift`): `addContextButton` now comes before the message field. `composerActions` is model picker, profile menu, Stop, Send. The model label stays right-aligned in its fixed width, so the spare room borders the flexible field.
- **Verified** — `scripts/build-app.sh`. In `build/Pre.app` (fake CLI settings), ⌘K Claude chat, cropped captures of the composer row: "⊕ Message … Default (recommended) Claude ⌄ ↑" with no gap.
- **Note** — General rule (human): never leave visible empty space between controls. Put spare width next to flexible elements.
- **Next** — Step 19 per Current state.

## Model button keeps its width while the effort changes · 2026-11-26

- **Request** — Moving the effort slider shifted the composer toolbar and the popover, because the button label changed width. Only the slider should move.
- **Changes** — `ChatModelPicker` (`Sources/Pre/ChatsUI.swift`) puts hidden copies of every label for the current model (no effort plus each level) under the visible one, so the button is always as wide as the widest. `ChatModelPicker.label/labels`.
- **Verified** — `swift build`, `scripts/build-app.sh`. In `build/Pre.app` with the popover open, CGEvent clicks set the slider to Medium and then High. `screencapture -R` of the composer row both times: the Claude menu and the popover arrow were at the same x, and only the trailing-aligned text changed.
- **Note** — The width still changes when the model changes. That's expected because the popover's model list stays in place. SwiftUI composer buttons aren't in the AX tree either, so measure with cropped captures.
- **Next** — Step 19 per Current state.

## Step 18c: model picker and thinking-effort slider · 2026-11-26

- **Request** — Add a separate model picker with a thinking-effort slider, and let profiles set defaults through settings.
- **Changes** — `Sources/EditorCore/AgentModels.swift` (`AgentModelOption`, the alias fallback, `AgentModelChoice.resolve`/`option`). `AgentEvent.modelsReported`, parsed from Claude's initialize `control_response`. `ChatProfile.model/effort` (in settings `"model"`, `"effort"`). `ChatSession.model/effort`, set by `select(profile)` when the profile has them and saved in the archive (optional fields, still v3). `ChatTurnRequest.model/effort`. `ClaudeChatAdapter` resolves chat → profile → `agent.claude.model/effort`. App (`ChatsUI.swift`): `AgentModelStore`, `ChatModelPicker` button + `ChatModelPopover` (model list with the CLI's descriptions, `Slider` over Default + the model's levels), `chatModel(_:)`. Settings › Chat Profiles: default model field and effort menu for CLI providers. PLAN row 18c, chats help topic, skill.
- **Verified** — `timeout 300 scripts/test.sh --filter "ClaudeChatAdapterTests|ChatProfilesTests|ChatArchiveTests|ChatSessionsTests|AgentEventModelTests"`: 58 passed (live model list: Fable 5.2 with low…max, Haiku 4.5 none; precedence and `"default"` sending no flag; profile round-trip; archive). The init-cancel test now expects `modelsReported` first. In `build/Pre.app` with the fake CLI replaying `claude-live-resume.jsonl`: the first turn stored the catalog and sent no `--model`, and the button read "Default (recommended)". The popover listed Default/Opus 5.5/Sonnet 5.5/Fable 5.2/Haiku 5.5/… with the slider. CGEvent clicks on Fable 5.2 and the slider, then a send, gave `--model fable --effort medium --resume …`, and the chat file saved model/effort.
- **Untested** — Exact slider stop: the estimated click landed on Medium, not High. Also the light-mode look, keyboard use of the popover, and the Settings profile model fields in the app.
- **Next** — Step 19 per Current state.

## Step 18 live check: Claude Code through Pre · 2026-11-26

- **Request** — Commit 18b and proceed. The human confirmed (two buttons) one live run, then 3 more turns after a fix.
- **Found and fixed** — Live turn 1 showed `--permission-prompts host` alone doesn't route prompts. Both actions were denied with `system` `permission_denied`. The CLI's own help text (read offline with `strings`, without running it) says host means "the SDK host or --permission-prompt-tool", so `ClaudeLaunchOptions` now adds `--permission-prompt-tool stdio`. Tool, approval and denial paths are relativized against the symlink-resolved folder too.
- **Verified live** (`claude 2.1.329` via a logging wrapper; `build/Pre.app -PreSettingsPath /tmp/pre-claude-live/settings.json`, folder `/tmp/pre-claude-live/ws`): Pre sent initialize and the message together and the CLI accepted them. Claude asked "Edit hello.txt", the card showed, a CGEvent click on Allow went through, and `hello.txt` became hello/world/live. The CLI exited after `result`. The follow-up ran with `--resume 1c1cd6…` and remembered the edit. Fixtures: `claude-live-host-without-prompt-tool.jsonl`, `claude-live-approval-edit.jsonl/.stdin`, `claude-live-resume.jsonl/.stdin` (scrubbed). `timeout 300 scripts/test.sh --filter ClaudeChatAdapterTests`: 11 passed, including the live replays.
- **Not exercised live** — Stop: the 200-line count finished before ⌘. arrived. It's covered by the step 8 live SIGTERM fixture and `stoppingTheConsumerEndsTheRunAsStopped`. Also not live: Deny, command approvals (`echo hi` was allowed by Claude's own rules) and a real sign-in.
- **Note** — Pre runs `<claude binary> --version` at every launch (`AppEnvironmentStore.refreshTools`). The human ruled local commands like this fine (2026-11-26), and AGENTS.md now says so.
- **Next** — Step 19 per Current state.

## Step 18b: Claude approvals in the chat (fixture-verified) · 2026-11-26

- **Request** — Commit 18a (`3b62301`) and proceed.
- **Changes** — `ProcessRunner`: `ProcessRequest.keepsStdinOpen`, `ProcessRun.writeStdin(_:)`/`closeStdin()` (`StdinWriter`, a serial queue; holds writes until launch; closed on exit). `ChatTurnControl` + `ChatAdapter.stream(_:control:)` (default forwards to `stream(_:)`). `ClaudeChatAdapter.interactiveApprovals` (`agent.claude.interactiveApprovals`, default on): host-prompt args, initialize + user message on stdin, answers as `control_response`, stdin closed after `result`/failure. App: `chatControls`, `answerChatApproval` (adds an Allowed/Denied notice), approval card with Deny / Allow (no Return shortcut, on purpose), and the empty-state text describes approvals. `fake-claude.sh` interactive mode. Help: chats topic.
- **Verified** — `timeout 300 scripts/test.sh --filter "ClaudeChatAdapterTests|ProcessRunnerTests|ChatSessionsTests"` 44 passed, plus the new `keptOpenStdinTakesWritesUntilClosed`. The new adapter tests answer the recorded `can_use_tool` with deny and allow and check the stdin lines, the badge and that the stream ends. In `build/Pre.app` (`-PreSettingsPath`, binary = wrapper replaying `claude-permission-request.jsonl` with a 0.3 s delay): the card "Run this command? echo hello-perm" with Deny/Allow, a needs-you badge and Working…. A CGEvent click on Allow added "Allowed Bash…", the reply finished and the fake process exited. A CGEvent click on 18a's **Sign In…** opened a terminal running `fake-claude.sh auth login`.
- **Untested** — Everything live: real Claude 2.1.329 accepting initialize + message without waiting, real allow/deny, follow-up `--resume` in host mode, stop, and sign-in.
- **Next** — The confirmed live run (Current state).

## Step 18a: Claude Code chat adapter (one-shot, resume, sign-in) · 2026-11-26

- **Request** — Proceed with the next PLAN step (18, Claude adapter). Done here as part 18a; host-answered approvals are 18b.
- **Changes** — `Sources/EditorCore/ClaudeChatAdapter.swift`: `ClaudeChatAdapter` (one `claude -p --output-format stream-json --verbose --include-partial-messages --permission-prompts none --permission-mode <setting>` run per turn via `ProcessRunner.startRaw` + login-shell env, cwd = main folder, `--add-dir` per reference folder, `--resume <agentSessionID>`, prompt after `--`; edit paths relativized; launch failure → new `AgentFailureKind.missingExecutable`) and `AgentPromptBuilder` (profile instructions + earlier turns only when not resuming; attachments bounded to 200 KB; Help passage text). `ChatProvider.claude`, built-in **Claude** profile, `ChatTurnRequest.resumeSessionID`, `ChatSession.agentSessionID` (set from `sessionStarted` for CLI providers), `ChatArchive` v3 saves it. App (`ChatsUI.swift`): `chatAdapter(for: .claude)` from `agent.claude.binary/model/permissionMode/effort`; `UnavailableChatAdapter` without a main folder; empty-state permission description in ordinary language; **Sign In…** (runs `<binary> auth login` via `runInTerminal`) and **Agent Settings…** rows under a failed turn. Fixture CLI `Tests/EditorCoreTests/Fixtures/AgentSpike/fake-claude.sh`. Help: chats topic; TEMPORARY lists the fake script.
- **Verified** — `timeout 300 scripts/test.sh --filter "ClaudeChatAdapterTests|ChatArchiveTests|ChatProfilesTests|ChatSessionsTests"`: 35 passed (new suite replays `claude-edit-and-resume.jsonl` through the real adapter + runner into a transcript, checks the args incl. `--resume` on the follow-up, signed-out, missing binary, stop, prompt, archive). In `build/Pre.app` with `-PreSettingsPath /tmp/pre-claude-check/settings.json` (`agent.claude.binary` = fake script, `agent.chatProfile` = Claude) on `/tmp/pre-claude-check/ws`: ⌘K, "Hello Claude", Return → notice "Not logged in · Please run /login", red failed badge, "Not signed in to Claude Code" row with **Sign In…**; `.pre/chats/1.json` is v3 with `agentSessionID`. No real `claude` was run.
- **Untested** — Clicking **Sign In…** (System Events `click at` hit the enclosing group; no terminal appeared), the missing-binary row in the app, and any live Claude run.
- **Next** — Step 18b per Current state.

## Gear folder icon for reference folders · 2026-11-26

- **Request** — Give reference folders a folder-with-gear icon so they read differently from plain (dynamic) folder entries.
- **Changes** — `SmartEntry.Kind.symbolName` in `Sources/Pre/SmartEntrySidebar.swift`: `.referenceFolder` is now `folder.badge.gearshape` (`.symbolVariant(.fill)` resolves the in-view fill). Help: `docs/help/01-workspaces.md`.
- **Verified** — `scripts/build-app.sh`, then `open build/Pre.app --args -PreSidebarFixture overflow`; the `swift-syntax` reference row showed the gear-badged folder. Quit Pre and verified it exited.
- **Untested** — The filled variant while the reference is open in a view.
- **Next** — Resume PLAN step 18 as described in Current state.

## Go › Restore Default Entries · 2026-11-26

- **Request and changes** — New Go menu item (last, after the entry list) that shows hidden built-in persistent entries again, re-pins unpinned ones and drops the custom persistent order; user-pinned entries stay pinned (and hidden if hidden). `EditorCommand.restoreDefaultEntries` (so ⌘L finds it), `SidebarPins.resetToDefaults()`, `SidebarClose.unhide(where:)`, `WorkspaceWindowModel.restoreDefaultEntries()` / `canRestoreDefaultEntries` in `WorkspaceWindow.swift`. Help: workspaces topic.
- **Verified** — `swift build` passed; `scripts/test.sh --filter SidebarPinsTests` 12 passed (new `resetToDefaultsRepinsBuiltInEntriesAndKeepsUserPins`). In `build/Pre.app` (`-PreSidebarFixture overflow`): item disabled at start; Go › pre then Workspace › Close or Hide Entry hid it and enabled the item; choosing it brought `pre` back at the top and disabled the item.
- **Note** — "Built-in" means `rawEntry(id:).isPersistent`; enabled whenever any unpinned/order override exists, even if the custom order equals the default. Not undoable with ⌘Z.
- **Next** — Resume PLAN step 18 per Current state.

## Trim the sidebar context menu · 2026-11-26

- **Request and changes** — Remove context-menu operations that are clearly easier another way. Sidebar rows (`SmartEntrySidebar.swift`) drop Open (click), Show Changes (badge), Open to the Right/Left/Above/Below (drag to an edge), Pin/Unpin (pin button) and Move Up/Down (drag); the unused reorder plumbing and `open(splitting:)` went too. Projects drops Open for files (click opens); folders keep Open since a click browses into them. Commands stay in the menu bar / ⌘L. Help: workspaces topic.
- **Verified** — `swift build` passed. In `build/Pre.app` (`-PreSidebarFixture minimal`), right-clicking Home showed only Open as Popup and Hide.
- **Note** — Kept on purpose: Open as Popup and Peek Changes (swipe is trackpad-only), Close/Hide, and Find results' split items (Find rows aren't draggable).
- **Next** — Resume PLAN step 18 per Current state.

## Trim the editor's context menu · 2026-11-26

- **Request and changes** — Remove system menus (Font, Writing Tools/Rewrite, AutoFill, etc.) from the context menu. `EditorTextView.menu(for:)` (`Sources/Pre/FileBuffer.swift`) now builds a fresh `NSMenu` instead of extending NSTextView's default: New Chat with Selection/File, Add to Chat, separator, Cut, Copy, Paste. `automaticallyInsertsWritingToolsItems = false` and `allowsContextMenuPlugIns = false` stop AppKit adding Writing Tools and Services. Help: editing topic.
- **Verified** — `swift build` and `scripts/build-app.sh` passed. In `build/Pre.app`, opened `Package.swift`, posted a right-click in the text, and read the menu with System Events: exactly New Chat with File, Add to Chat, separator, Cut, Copy, Paste (no AutoFill/Font/Writing Tools).
- **Note** — Only the editor text view changed. Terminal/task views already build their own menu; single-line text fields (unified input, Find, rename) still show the system field menu.
- **Next** — Resume PLAN step 18 per Current state.

## Show new commits and other entries before the AFM re-rank · 2026-11-26

- **Request and changes** — Apply the same rule to commit history and other entry types. In `DynamicSidebarOrder.sorted`, an entry missing from `preferredOrder` that has activity (opened or created: files, folders, terminals, chats, task runs) ranks first. One without activity (a new commit) takes its group's best listed place minus 0.5, so it neither sinks nor moves the group. Commits keep newest-first order within their group (`commitRank`), as past terminals already did. Closing a terminal calls `WorkspaceIntelligenceState.transferBoost` so the past terminal keeps the terminal's boosted slot. Past chats keep their ID, so they need nothing. Help: on-device intelligence topic.
- **Verified** — `swift build` passed. `timeout 400 scripts/test.sh --filter "newlyOpenedEntriesSkipStaleBoost|newCommitTakesGroupPlace|dynamicSidebarOrder|DynamicSidebarOrderTests|curated|Curated|SidebarBoost"`: 10 tests passed. The app path was not exercised.
- **Needs human check** — With the model on, commit (or pull) and close a terminal: the new commit should be at the top of Commits, and the past terminal where the terminal was.
- **Next** — Resume PLAN step 18 per Current state.

## Show opened files before the AFM re-rank · 2026-11-26

- **Request and changes** — Opened files and folders should show in the sidebar right away instead of waiting for the AFM smart boost (unless pinned). `DynamicSidebarOrder.sorted` now ranks entries missing from `preferredOrder` ahead of listed ones (by recency), including for visible-row limits, which previously cut them. `WorkspaceIntelligenceState.promoteOpened` drops a just-opened ID from the boosted and pending orders; called from `openFile`, `openFolder`, explorer drags into the main area, and explorer Open as Popup. Help: on-device intelligence topic.
- **Verified** — `swift build` passed. `scripts/test.sh --filter "newlyOpenedEntriesSkipStaleBoost|dynamicSidebarOrder|DynamicSidebarOrderTests"`: 8 tests passed. The full suite hung with no output and was killed after 30 min (not investigated). The app path was not exercised.
- **Needs human check** — With the model on, open a file from Projects while a boost is applied: it should appear at the top at once, then may move when the boost re-runs.
- **Note** — While the sidebar is held (pointer/focus inside), new entries still go last per the held order, so rows don't move under the user.
- **Next** — Resume PLAN step 18 per Current state.

## Drop highlight for external files · 2026-11-26

- **Request and changes** — Show visual feedback while dragging files or folders from another app over a window. `ExternalFileDropTarget.swift` draws a tinted accent outline with a centered “Drop to open in this window” badge while an external copy drag is over the window, clearing it on exit, end and drop. Updated the workspaces Help topic.
- **Verified** — `scripts/build-app.sh` signed the app. With the `minimal` fixture, held a Finder drag of DropMe.txt over the window (`scripts/pointer.swift drag … --no-up`) and the capture showed the outline and badge. Releasing opened DropMe.txt in the editor with no highlight left. Quit Pre and verified exit.
- **Needs human check** — Highlight look in light mode; the outline’s 12 pt corners sit inside the window’s larger corner radius. Dragging out of the window without dropping (should clear) was not exercised.
- **Next** — Resume PLAN step 18 per Current state and verify fixture stream replay and the signed-out UI.

## Open workspace folders from the app icon · 2026-11-26

- **Request and changes** — Committed window drops as `7b299b7`. Declared `public.folder` in Info.plist and routed app-open events through the workspace registry using the scene action from PreApp. Updated the workspaces Help topic.
- **Verified** — `scripts/build-app.sh` signed the bundle. Dragged Workspace A in Finder onto the closed app’s icon and saw a single Workspace A window. Used `open -a "$PWD/build/Pre.app" "$d/Workspace B"` and then Workspace A. Accessibility showed B and A, then A and B. Launch Services reported the icon accepts a folder and declines Example.txt. Explicitly sending that file left the workspace showing. Quit Pre and verified exit.
- **Note** — The app is an alternate folder handler. The open-event handler checks the content type independently.
- **Next** — Resume PLAN step 18 per Current state and verify fixture stream replay and the signed-out UI.

## Open external file and folder drops · 2026-11-26

- **Request and changes** — Open files and folders dragged from other apps in the receiving window. `ExternalFileDropTarget.swift` reads the dropped file URLs and uses `WorkspaceWindowModel.openItem`, shared with File › Open…. Updated the workspaces Help topic.
- **Verified** — `scripts/build-app.sh` signed the app. Used Finder and `scripts/pointer.swift drag` to drop a file onto the main area, a folder over its editor, and four selected items onto the sidebar. Accessibility showed the file focused, then the folder explorer in the same single window, then all four entries. Quit Pre and verified exit with `pgrep -x Pre`.
- **Next** — Resume PLAN step 18 per Current state and verify fixture stream replay and the signed-out UI.

## Rename the Open commands · 2026-11-26

- **Request** — Label the current-window action Open… and the workspace action Open Workspace Folder….
- **Changes** — Updated CommandRegistry, the Home button, the workspace guide and the current design and plan.
- **Verified** — Ran `scripts/build-app.sh`. System Events read Open… (⌘O) and Open Workspace Folder… (⇧⌘O) from the signed app’s File menu. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 from Current state.

## Swap the two Open shortcuts · 2026-11-26

- **Request** — Use ⌘O for the current window and ⇧⌘O for a workspace folder.
- **Changes** — Swapped the defaults in CommandRegistry and updated the workspace guide and keyboard-driving instructions.
- **Verified** — Ran `scripts/build-app.sh`. ⇧⌘O opened Main, ⌘O opened External as its focused folder entry with one window, and ⇧⌘O opened Second alongside Main. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 from Current state.

## Shortcut for Open in Current Window · 2026-11-26

- **Request** — Add an intuitive shortcut to Open in Current Window….
- **Changes** — Set ⇧⌘O in CommandRegistry and documented it in the workspaces help topic.
- **Verified** — Ran `scripts/build-app.sh`, opened a scratch workspace, pressed ⇧⌘O and selected an external folder. Accessibility reported one Main window and its main-area.json recorded the folder as both recent and displayed. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 from Current state.

## Explicit Open in Current Window command · 2026-11-26

- **Request** — Give the dynamic-entry action its own explicit name and keep Open Folder… for workspaces.
- **Changes** — Updated the Open Item descriptor in CommandRegistry and the workspaces help topic. File and command search both use the descriptor.
- **Verified** — Ran `scripts/build-app.sh`. In the signed app, used File › Open in Current Window… for an internal and an external folder, then ⌘L → `/open in current window` for files in each. Accessibility reported only the Main window after every selection. Its main-area.json recorded both recentFolders and both recentFiles. Quit Pre.
- **Next** — Resume PLAN step 18 from Current state.

## Open files and folders in the current window · 2026-11-26

- **Request** — Add a searchable Open… command and menu item for internal or external files and folders.
- **Changes** — Registered Open… in CommandRegistry and CommandRouting, added it to WorkspaceCommands, and extended the WorkspaceRegistry picker to accept either kind. Reuses the existing file and folder entries. Updated the workspaces help topic.
- **Verified** — `scripts/build-app.sh` built and signed Pre. In the bundled app, File › Open… opened one internal and one external file and folder each in the same workspace. Its `.pre/main-area.json` contained both file paths in recentFiles and both folder paths in recentFolders. ⌘L → `/open` showed Open… in the File category.
- **Note** — ⌘O still opens a main folder. Open… has no default shortcut.
- **Next** — Resume PLAN step 18 from Current state.

## Folder drops into the sidebar · 2026-11-26

- **Request** — Commit file drops, then support the same two sidebar drop zones for folders.
- **Changes** — File drops committed as `1a3f629`. SmartEntrySidebar, SwipeController and WorkspaceWindow now use the same drop handling for file and folder IDs. Subfolders become recent folder entries, and main and reference folders reuse their existing entries. Updated the workspaces help topic.
- **Verified** — `scripts/build-app.sh` signed the app. Five folder, ordering and insertion tests passed with `scripts/test.sh --skip-build --filter 'FolderEntryTests|droppedFileLeadsUntilNextActivity|reorderTargetResolvesSlotsGapsBoundariesAndNoOps'`. In the bundled app, dragged Alpha before Chat to pin it, Beta into empty lower space, Alpha onto Beta to unpin it, and Beta onto Alpha. Accessibility confirmed each pin state and row order. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 from Current state.

## File drops into the sidebar · 2026-11-26

- **Request** — Pin a file at a precise location or drop anywhere below the pins to lead the dynamic list temporarily.
- **Changes** — Extended the sidebar drag destination and insertion geometry in SmartEntrySidebar and SwipeController. WorkspaceWindow records the file and updates pins or dynamic activity. DynamicSidebarOrder gives the drop priority until the next activity. Updated the workspaces help topic.
- **Verified** — `scripts/build-app.sh` built the signed app. The parallel test run stalled, then `scripts/test.sh --skip-build --no-parallel` passed all 412 tests. In the bundled app, dragged Alpha.swift from Projects before Chat and Beta.swift into empty lower space. Accessibility and main-area.json confirmed the pin slot and recent file. Dragging Alpha onto the Beta row unpinned Alpha and placed it first. Clicking Beta in Projects moved Beta ahead of Alpha. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 from Current state.

## Search all registered window commands · 2026-11-26

- **Request** — Make Add Reference Folder searchable through a general rule.
- **Changes** — The unified input enumerates the command registry, supplements it with native menu actions, and shares command availability and dispatch with window menus in `CommandRouting.swift`. Intent suggestions consume the same catalog. The input restores focus before execution. Updated `docs/help/03-unified-input.md`.
- **Verified** — `scripts/test.sh` passed 411 tests and `scripts/build-app.sh` produced the signed app. In Home, ⌘L → `/add reference` had no command row. ⌘L → `/open folder` opened a temporary main folder. The same reference query then showed one File result. Return opened the picker, choosing Reference opened its explorer, and its path appeared in the main folder’s `.pre/references.json`. Quit Pre and verified `pgrep -x Pre` returned no process.
- **Note** — Command availability is rechecked on execution. The UI check covered folder commands. Other commands were not individually exercised.
- **Next** — Resume PLAN step 18 from Current state.

## Explorer popup next to the click · 2026-11-26

- **Request** — Option 1 from the follow-up: explorer "Open as Popup" opens next to the right-clicked point (roomier side), not beside the whole explorer pane. Find and Changes keep the beside-the-view rule.
- **Changes** — `PopupPlacement.besidePointerFrame` in `Sources/EditorCore/PopupPlacement.swift`: the near edge sits 16 pt from the click on the roomier side and narrows to fit that side (420 pt minimum). If neither side fits, it centres on the click; vertically it centres on the click, as before. `Popup.Origin.pointer(source:)` and `viewOrigin(besidePointer:)` in `SwipeController.swift`. `WorkspaceWindowModel.presentPointerPopup`, used by both explorer "Open as Popup" items (`FileExplorer.swift`). Help: `docs/help/01-workspaces.md`. Skill: `references/sidebar-swipes-popups.md`. Tests: `PopupBesidePointerPlacementTests`.
- **Verified** — `scripts/test.sh --filter Popup` passed 32 tests. In `build/Pre.app -PreSwipeDebug YES` with a full-width Columns explorer on this repo: `docs` › right-click `syntax.md` at (500, 162) › Down Down Return logged `point=(500.0, 162.0)`. The capture showed the popup's left edge at about x 516 and its header at the row's height. Before the change, a full-width pane gave a centred popup. Quit Pre and verified it exited.
- **Untested** — The left-of-click case in the app (only covered by unit tests); Outline and Icons modes.
- **Needs human check** — Whether the popup covering columns to the right of the click feels right.
- **Next** — Resume PLAN step 18 as described in Current state.

## Predictable Open as Popup placement · 2026-11-25

- **Request** — In the file explorer, the popup from right-click › Open as Popup should appear in a more predictable place.
- **Changes** — `SwipeController.viewOrigin` in `Sources/Pre/SwipeController.swift` used the pointer when the menu item was chosen. That position depended on where the menu opened and which item was clicked. A keyboard choice fell back to the centered command position. Now the swipe monitor records the last right-click or Control-click in the window (`contextClick`). `NSMenu` begin and end tracking observers keep that point for the menu it opened (`contextMenuClick`, valid until 1 s after the menu closes). Popups opened from those menu actions are placed beside the view, level with the clicked row. This covers Projects, Find and Changes "Open as Popup". `SwipeDebug` logs `viewOrigin` points. Help: `docs/help/01-workspaces.md`.
- **Verified** — In `build/Pre.app -PreSwipeDebug YES` on this repo, in Columns mode: right-clicking `PLAN.md`, then Down Down Return logged `point=(990.0, 505.0)`, the clicked row; before the change it logged `point=nil` (command placement). Right-clicking `.gitignore` and clicking the menu item logged `point=(990.0, 330.0)`. The capture showed the popup left of the explorer, clamped at the top. Quit Pre and verified it exited.
- **Note** — A context-menu action reaches `currentEvent` as an in-window `keyUp` (keyboard) or an out-of-window `leftMouseUp` (click). Neither can be used to tell where the menu came from, so the code uses the menu tracking notifications.
- **Needs human check** — Whether level-with-row beside the view feels right for rows near the bottom of a tall window.
- **Next** — Resume PLAN step 18 as described in Current state.

## Folder entries · 2026-11-25

- **Request** — Add a "Folder" entry type that works like a reference folder. It opens by dragging from the explorer, right-click › Open, or commands. It is dynamic like files, with 3 visible by default.
- **Changes** — `SmartEntry.folder(_:relativeTo:)` and `Kind.showsExplorer` in `Sources/EditorCore/SmartEntry.swift` (reuses the unused `.folder` kind and the `folder:<path>` ID). Explorer key scope covers `.folder` (`Keybindings.swift`). New setting `sidebar.visibleRecentFolders` (default 3) is the `.folders` group limit in `SidebarCloseUI.swift`. `MainAreaStore.File.recentFolders` is optional, so the version is unchanged. App: `openFolder(_:)` / `folderEntry(_:)` in `WorkspaceWindow.swift` (main/reference paths open their own entry). Folders live in `recentFiles`, with drop, restore, save and rename support, and are hidden from the list when the path is the main folder or a reference. Explorer folder rows get the drag overlay plus Open / Open as Popup (`FileExplorer.swift`). In Outline mode, a folder row click toggles it because the overlay covers the chevron. The unified input lists folders as `path/` (`QuickOpenFile.collect(_:folders:)`). Views that showed only main/reference explorers now check `showsExplorer`. Help: `docs/help/01-workspaces.md`. Skill: `references/splits-and-drag.md`. Tests: `Tests/EditorCoreTests/FolderEntryTests.swift`.
- **Verified** — `scripts/test.sh --filter 'FolderEntryTests|SidebarCloseTests|SidebarPinsTests|DynamicSidebarOrderTests|MainAreaStateTests|SettingsTests'` passed 67 tests. In `build/Pre.app` on `/tmp/pre-folder` (Columns mode): right-click `alpha` › Open showed a dynamic `alpha` entry with its explorer. `pointer.swift drag` of `beta` to the right edge split `pre-folder | beta`. ⌘L `gamma/` Return opened gamma. Right-click `delta` › Open left `delta, gamma, beta` in the sidebar, with alpha over the limit; `main-area.json` had `recentFolders` with all 4. Quit and reopen restored `delta` in its view and the same 3 rows. Quit Pre and verified it exited.
- **Note** — While the sidebar holds keyboard focus, its order is held (`heldSidebarOrder`). A folder opened from the explorer's context menu right after a sidebar click doesn't appear until focus leaves the sidebar, and files behave the same way.
- **Untested** — Outline and Icons modes for folder drag/click, renaming an opened folder on disk, a folder entry whose path later becomes a reference.
- **Fix (human: setting not showing)** — Settings › General › Sidebar lists its limit rows by hand in `generalSections` (`SettingsView.swift`), so the schema descriptor alone didn't show it. Added a `Visible Recent Folders` stepper (−1…20) and updated `docs/help/06-settings.md`; the native-editor skill now says new dynamic categories need that row too. Verified with System Events in `build/Pre.app`: ⌘, showed `Visible Recent Folders` with `3 folders`. Quit Pre.
- **Needs human check** — Outline row click now toggling folders (was select-only, with double-click to toggle); a real trackpad folder drag.
- **Next** — Resume PLAN step 18 as described in Current state.

## Location after outside files in the sidebar · 2026-11-25

- **Request** — Mark sidebar files that aren't from the project folder; chose the parent location after the name (like terminals' `· ~/pre`) over a gear badge or a color (color is reserved for state, DESIGN.md).
- **Changes** — `SmartEntry.outsideLocation(of:folders:home:)` in `Sources/EditorCore/SmartEntry.swift` returns the parent folder with `~` when a file is outside the main and every reference folder. `SmartEntryRow.inlineDetail` in `Sources/Pre/SmartEntrySidebar.swift` shows it for `.file` entries; also in the tooltip and accessibility label. Tests: `OutsideLocationTests` in `Tests/EditorCoreTests/WindowFoldersTests.swift`. Help: `docs/help/01-workspaces.md`.
- **Verified** — `scripts/test.sh --filter OutsideLocationTests` passed 2 tests. In `build/Pre.app` with this repo (+ reference `paperi`), Tasks › Edit Global Tasks… opened `~/Library/Application Support/Pre/tasks.json`; its row read `tasks.json …ort/Pre` (head truncation) and repo/reference files showed nothing extra. Deleted the global tasks.json the check created; quit Pre.
- **Fix (human couldn't see it)** — A long file name has layout priority, so the location was squeezed to zero width (`tasks.json` only worked because its name is short; the earlier "restore" theory was wrong). The location now has a 64 pt minimum width for files; `THIRD_PARTY_NOTICES.md` from a removed reference reads `THI….md …ts/paperi`.
- **Scope change (human)** — Anything outside the main folder is external: reference folder rows show their parent (`blender · ~/Documents`) and their files show their folder (`parts_a…sis.json …s/blender`); verified in `build/Pre.app` after ⌘O on this repo with reference `blender`.
- **Note** — Only the main folder counts as inside. Unified log shows nothing from Pre, so I used a temporary file log in `/tmp` (removed).
- **Needs human check** — Whether the truncated name plus location reads well; an alternative is showing only the parent folder name inline (full path stays in the tooltip).
- **Next** — Resume PLAN step 18 as described in Current state.
