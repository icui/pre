# Implementation handoff

## Current state

- Steps 1–18d are complete. Claude chat supports approvals, model selection and session resume. Modes (Ask, Plan, Code) and providers have separate composer buttons. See PLAN.md for product intent, the log for verification, and the matching editor skills for implementation details.
- Step 19 adds Codex to that composer via the installed CLI’s noninteractive exec JSONL protocol. The effective sandbox is saved alongside the thread ID. Changing sandbox starts a fresh thread with the recent transcript. The shared model picker reads the Codex CLI’s local catalog, including model-specific effort levels.
- All provider/account calls, including login-status probes, need the human’s confirm button per AGENTS.md. Use fixture executables for automated checks. Run the test wrapper with a timeout and filter. Test the bundle in build/Pre.app and quit it afterwards. Commit only on request.
- Planned order after Codex is 19b Antigravity, 19c skills behind modes, then 20 change review. Repo is icui/pre (origin, SSH).
- **Next** — Start PLAN step 19b with the installed Antigravity CLI’s offline help and version. Identify streaming, resume, approval and sign-in support before requesting confirmation for any provider-backed spike.

**Needs human check**
- Codex real sign-in and live Stop (fixture Stop verified). Claude real sign-in, Deny and profile switching. See previous log entries for interaction checks.
- Prior UI checks carry forward for chat context and split placement, model picker feel, AFM3 ranking and preview, worktrees, terminal scrolling, keyboard input methods and appearance.

## Log

## Codex models in the shared picker · 2026-11-26

- **Request** — Add Codex models to the picker and align behavior across providers.
- **Changes** — AgentModels.swift parses visible models and their effort levels from the installed CLI cache. ChatsUI.swift refreshes the list using the login environment’s CODEX_HOME and the shared picker. A missing cache falls back to the CLI default. Claude and Codex share selection, effort controls and next-turn behavior. Updated the chats Help topic and agent-sessions skill.
- **Verified** — `timeout 180 scripts/test.sh --filter 'CodexChatAdapterTests|ClaudeChatAdapterTests'` passed 19 tests. `scripts/build-app.sh` signed the bundle. In a scratch chat the picker showed Claude and Codex catalogs, including GPT-6.2-Sol and GPT-6.2-Astra. Selected Sol and incremented effort. The label showed Low and the fixture executable received `--model gpt-6.2-sol` and `-c model_reasoning_effort=low`. Quit Pre and verified exit.
- **Next** — Continue step 19b as described in Current state.

## Step 19 live check · 2026-11-26

- **Request** — The human confirmed exactly two Codex turns in a scratch folder.
- **Verified** — Opened build/Pre.app on a fresh workspace using an isolated Code profile with provider codex and workspace-write. Sent “Create hello.txt containing spike” and “What does hello.txt contain?” via Return. Codex CLI 0.171.0 created a five-byte file containing exactly `spike`. The resumed turn answered that it contains `spike`. Both JSONL streams and the chat archive reported the same thread ID. Saved the path-normalized streams in Tests/EditorCoreTests/Fixtures/AgentSpike/codex-live-{start,resume}.jsonl.
- **Note** — This write used a shell command. Codex reported command execution without a file_change event, so Pre lacked an edit event for its review badge. Carry shell-created files into step 20’s workspace change detection. Live sign-in and Stop remain untested. Stop and signed-out UI were fixture-verified.
- **Next** — Start 19b per Current state.

## Step 19 · Codex chat adapter · 2026-11-26

- **Request** — Proceed with the next step. Added Codex to the model picker, workspace default, chat adapter and provider-specific sign-in/settings actions. The adapter uses ProcessRunner and the existing Codex exec parser. Help is in docs/help/08-chats.md.
- **Verified** — `timeout 180 scripts/test.sh --filter 'CodexChatAdapterTests|ChatArchiveTests'` passed all seven tests. Recorded edit/resume produced the edit notice and follow-up reply. Both missing-login and missing-binary events reached the adapter. `scripts/build-app.sh` built and signed build/Pre.app.
- **App check** — Launched the bundle with an isolated -PreSettingsPath, agent.defaultProvider set to codex and agent.codex.binary set to a fixture wrapper. In a scratch folder, ⌘K showed Ask · Codex and read-only. Sending “Hello fixture” showed “Not signed in to Codex” and “Sign In…”. Follow-ups displayed “spike”. Stop on a delayed fixture displayed “Stopped.” Quit Pre and confirmed it exited.
- **Note** — Installed CLI reports 0.171.0. Noninteractive exec emits completed messages and tool events. Reference folders are never passed as writable roots. The picker offers the CLI default and supports a configured model. No account command was run.
- **Needs human check** — Real edits, resume, cancellation and sign-in with the installed account. The confirmation for the scratch edit and follow-up was requested.
- **Next** — Resume at the live Codex verification in Current state.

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
