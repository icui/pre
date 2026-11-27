# Implementation handoff

## Current state

- Steps 1–18d are complete. Claude chat supports approvals, model selection and session resume. Modes (Ask, Plan, Code) and providers have separate composer buttons. See PLAN.md for product intent, the log for verification, and the matching editor skills for implementation details.
- Step 19 adds Codex to that composer via the installed CLI’s noninteractive exec JSONL protocol. The effective sandbox is saved alongside the thread ID. Changing sandbox starts a fresh thread with the recent transcript. The shared model picker reads the Codex CLI’s local catalog, including model-specific effort levels. The picker uses a fixed title and action bar with nine points of vertical padding and native scroll edges. Configure Models uses labeled switches to save app-wide visibility by provider and model ID.
- All provider/account calls, including login-status probes, need the human’s confirm button per AGENTS.md. Use fixture executables for automated checks. Run the test wrapper with a timeout and filter. Test the bundle in build/Pre.app and quit it afterwards. Commit only on request.
- Step 19b adds Antigravity chat over ACP (`agy acp`, verified with agy 1.5.16). There is one process per turn: initialize, session/new or session/resume, then session/prompt. Permission requests appear in the chat as Allow/Deny. Read-only profiles decline edits and commands automatically. Pre doesn't choose the model or mode yet. Planned order after it is 19d persistent agent processes (added 2026-11-26; Antigravity first), 19c skills behind modes, then 20 change review. Repo is icui/pre (origin, SSH).
- **Next** — Continue PLAN step 19d. The fixture-mode guard is done. Keep one `agy acp` process per window, holding one session per chat, and replay it with a multi-session fake-agy. It works when two chats share one process (`pgrep -f 'fake-agy'` shows one) and a follow-up reaches it without a new launch.

**Needs human check**
- The Antigravity picker shows only Gemini 4 Neon, Orchestrator (Neon) and Claude Opus 5.5, because `PreHiddenModels.antigravity` hides the other nine, including Antigravity Default. Confirm those switches are what you meant.
- Antigravity live chat in Pre, Stop mid-turn and Sign In… (`agy acp --login`). The signed-out reply is synthetic in the fixture.
- Codex real sign-in and live Stop (fixture Stop verified). Claude real sign-in, Deny and profile switching. See previous log entries for interaction checks.
- Prior UI checks carry forward for chat context and split placement, model picker feel, AFM3 ranking and preview, worktrees, terminal scrolling, keyboard input methods and appearance.

## Log

## Fixture-only launch guard (step 19d, part 1) · 2026-11-26

- **Request** — "Proceed with agy fix": find out why a fixture check ran the real `agy`, and stop it from happening again.
- **Cause** — Not proven, because the unified log has nothing for Pre. The likely cause is that `tell application "Pre" to activate` ran 3 s after `open … --args`, while the freshly signed app was still starting. It launched Pre without `-PreSettingsPath`, so the Antigravity binary fell back to `agy` on PATH. The restored chat still showed "Agy Code" from its archive, which hid the missing settings.
- **Changes** — `WorkspaceWindowModel.fixtureGuarded` (`ChatsUI.swift`): with `-PreAgentFixturesOnly YES`, the Claude, Codex and Antigravity executables, and sign-in, resolve only to `fake-*` scripts at absolute paths; anything else becomes `/fixture-mode-blocked/<name>`. The new `scripts/open-fixture-app.sh` quits Pre, launches it with both arguments and checks them with `ps`, and quits Pre if they're missing. Updated AGENTS.md (CLAUDE.md links to it), docs/TEMPORARY.md and the agent-sessions skill.
- **Verified** — `scripts/build-app.sh`. With `scripts/open-fixture-app.sh /tmp/pre-agy-check/guard.json`, the Antigravity binary was a logging spy script not named `fake-`. Sending "Hello" in a new chat in `/tmp/pre-agy-check/ws2` showed "Antigravity not found". The spy log had only the Settings › Tools `--version` probe, so the chat never ran it. Relaunched with `fake-agy.sh` and sent "Create hello.txt": both Allow cards appeared (the command card no longer repeats its text), the reply came back with the review badge, and `PreAgentModels.antigravity` was stored. The model picker listed the Antigravity group, filtered by the human's hidden-model choices. Quit Pre and verified exit.
- **Next** — See Current state.

## Antigravity model picker (step 19b, part 2) · 2026-11-26

- **Request** — "Are you able to access the Antigravity model list?", then "yes" to wiring it into the picker.
- **Spike** — With the human's confirmation, ran `setters.py` once: `agy acp`, initialize, session/new, and the setters, with no prompt sent. `session/set_config_option` (`model` → gemini-3.8-flash, `thought_level` → low) replied with the updated `configOptions`. `session/set_model` replied `{}`. Saved as `Fixtures/AgentSpike/antigravity-live-config.acp`.
- **Changes** — `AntigravityACPClient` reports `modelsReported` from the session reply. It lists "Antigravity Default" plus the `configOptions` families, each with the levels that its `availableModels` ids carry. When the chat, or its profile, picks a model or effort, the client sends `set_config_option` for the model (id 4), then the thinking level (id 5), then the prompt. A refused setting becomes a warning. Antigravity appears in Configure Models. Updated docs/help/08-chats.md and the skill.
- **Verified** — `scripts/test.sh --filter AntigravityChatAdapterTests` passed 4 tests (the new `modelsAndConfigSetters` replays the recorded setter replies). `scripts/build-app.sh` succeeded. The picker itself wasn't checked in the app; see the incident below.
- **Incident (unresolved)** — I relaunched `build/Pre.app` with `-PreSettingsPath /tmp/pre-agy-check/settings.json` (Antigravity binary set to `fake-agy.sh`). I then sent "What file did you create?" in the restored Antigravity chat. Pre started the **real** `agy acp`, which resumed session f6240bc9 in `/tmp/pre-agy-check/ws` and replied (`~/.gemini/antigravity-cli/log/acp-server-20261126_205409-88684.log`). This was not confirmed. `ps` showed the argument reaching Pre, the settings file was unchanged, and the installed ~/Applications/Pre.app (Nov 24) doesn't know Antigravity. The same settings used the fake correctly at 20:44. The cause is unknown.
- **Next** — See Current state.

## Antigravity chat over ACP (step 19b, part 1) · 2026-11-26

- **Request** — Proceed to the next step (19b, Antigravity adapter).
- **Spike** — The offline `agy --help`, `agy help acp` and `agy changelog` show an ACP server (`agy acp`) with modes, `session/resume` and `--login`. With the human's confirmation, ran one recording driver: two `agy acp` processes in `/tmp/agy-spike-work` with the prompts named in the question. Turn 1 asked permission for `write_file` and `run_command` (options allow/deny, string ids) and ended `end_turn`. Turn 2 used `session/resume` and remembered the file. Saved as `Tests/EditorCoreTests/Fixtures/AgentSpike/antigravity-live-{start,resume}.acp` with `fake-agy.sh`. Protocol details are in the agent-sessions skill.
- **Changes** — `Sources/EditorCore/AntigravityChatAdapter.swift` (`AntigravityACPClient` state machine and `AntigravityChatAdapter`). Added `ChatProvider.antigravity` and `AgentProvider.antigravity` (sign-in `agy acp --login`). Added the `agent.antigravity.binary` setting, the Default Provider option, Settings › Tools `agy`, the picker entry "Antigravity Default", and the chat description, sign-in and missing-binary buttons (`ChatsUI.swift`). Updated docs/help/08-chats.md and the skill.
- **Verified** — `scripts/test.sh --filter AntigravityChatAdapterTests` passed 3 tests: replayed approvals, edit and resume, read-only auto-deny, signed-out and missing binary. In `build/Pre.app` with `-PreSettingsPath /tmp/pre-agy-check/settings.json` (fake-agy, and a custom "Agy Code" profile with provider antigravity), ⌘K → "Create hello.txt" showed the Edit this file? card and the needs-you badge. Allow → Run this command? → Allow → the reply streamed with the Edited row and the review badge. The follow-up "What file did you create?" resumed (fixture reply). Quit Pre and verified exit.
- **Note** — A first app check used the built-in Code profile. It suggests Claude, so it started a real `claude -p` with "Create hello.txt" without confirmation. Quitting Pre stopped it at the edit approval, and no file was written. For fixture app checks, set `agent.claude.binary`/`agent.codex.binary` to a missing path and use a profile whose provider is the one under test. The related-suite run (`--filter ChatProfilesTests`) hung and was stopped after 450 s. It was not rerun.
- **Next** — See Current state.

## Increase model picker button clearance · 2026-11-26

- **Request and change** — Give Configure Models more breathing room and balance its margins. Increased the shared vertical inset in ChatsUI.swift from six to nine points.
- **Verified** — Ran `scripts/build-app.sh`, opened File → New Chat → model picker, and checked the footer crop. The scroll frame ended at y=825 and the button began at y=834. The visible gaps at the divider and lower rim were about nine points each.
- **Needs human check** — Confirm the revised spacing looks balanced at your display scale.
- **Next** — Resume step 19b from Current state.

## Center the model picker footer button · 2026-11-26

- **Request** — Correct the low button position in the compact footer.
- **Changes** — In ChatsUI.swift, moved the bottom scroll margin into the list contents and gave the footer six points of padding on each vertical edge.
- **Verified** — Built with `scripts/build-app.sh`. In New Chat → model picker, checked a cropped screenshot and the accessibility frames. The list ended at y=831 and Configure Models began at y=837. The 24-point button had six points of visible clearance above and below. Opened Configure Models and pressed Done. Quit Pre and verified exit.
- **Next** — Resume step 19b from Current state.

## Compact model picker footer · 2026-11-26

- **Request** — Reduce the height of the background around Configure Models.
- **Changes** — Reduced vertical padding on the bottom safe-area bar in ChatsUI.swift from 10 to 3 points.
- **Verified** — Ran `scripts/build-app.sh`, then opened New Chat → model picker → Configure Models → Done. Accessibility frames in both modes showed a 368-point popover, down from 382, with a 260-point scroll area and a 24-point action button. Quit Pre and verified exit.
- **Next** — Resume step 19b from Current state.

## Model picker scroll edges · 2026-11-26

- **Request** — Address the cutoff at both ends of the picker and check the system app convention.
- **Changes** — In ChatsUI.swift the list runs between native safe-area bars with scroll-content margins. Added usage to the chats help topic and the layout pattern to the native-editor skill.
- **Verified** — Compared the toolbar and scroll area in System Settings and checked Apple's scroll view guidance. Ran `scripts/build-app.sh`, opened File → New Chat → model picker → Configure Models, inspected the top, scrolled partway and captured the native blur at both bars. Scrolled to the end in both modes. The final switch and Fixture row ended at y=810, above the fixed action at y=833. Quit Pre and verified exit.
- **Next** — Resume step 19b from Current state.

## Model visibility switches · 2026-11-26

- **Request** — Modernize the checklist, correct its scrollbar position and record the control preference.
- **Changes** — ChatsUI.swift uses labeled native switches and insets row contents inside a full-width scrolling region. Updated AGENTS.md with control and scrollbar guidance and docs/help/08-chats.md with switch usage.
- **Verified** — `scripts/build-app.sh` signed the bundle. Opened New Chat → model picker → Configure Models. Accessibility frames showed a 300-point scroll area ending at x=1427 and a scrollbar ending at x=1428. Switched Opus 5.5 off and on, confirmed its picker row disappeared and returned, then quit Pre and verified exit.
- **Next** — Resume step 19b from Current state.

## Model picker visibility · 2026-11-26

- **Request** — Remove the picker footer help and configure which vendor models appear as catalogs change.
- **Changes** — ChatsUI.swift adds Configure Models for Claude and Codex. Save hidden IDs per provider, show additions automatically and prune retired IDs on catalog refresh. AgentModels.swift distinguishes an unreadable Codex cache from a valid empty catalog. Updated docs/help/08-chats.md.
- **Verified** — `timeout 120 scripts/test.sh --filter catalogChoicesUseCodexModelAndEffortOnStartAndResume` passed. `scripts/build-app.sh` signed the bundle. In File → New Chat, opened Configure Models, unchecked Opus 5.5 and chose Done. Its row disappeared, then returned after rechecking it. Quit Pre and verified exit. Vendor catalog turnover was not exercised live.
- **Note** — Hiding the model a chat uses leaves its selection and effort intact.
- **Next** — Resume step 19b from Current state.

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
