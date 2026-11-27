# Implementation handoff

## Current state

- Steps 1–18d are complete. Claude chat supports approvals, model selection and session resume. Modes (Ask, Plan, Code) and providers have separate composer buttons. See PLAN.md for product intent, the log for verification, and the matching editor skills for implementation details.
- Step 19 added Codex to that composer (exec JSONL until 19d, now app-server). The effective sandbox is saved alongside the thread ID. Changing sandbox starts a fresh thread with the recent transcript. The model picker reads each provider's models, and Configure Models saves app-wide visibility.
- All provider/account calls, including login-status probes, need the human’s confirm button per AGENTS.md. Use fixture executables for automated checks. Run the test wrapper with a timeout and filter. Test the bundle in build/Pre.app and quit it afterwards. Commit only on request.
- Step 19d (in progress) is the shared agent framework in `AgentConnection.swift`: `AgentLaunchSpec` plus `AgentConnection<Client: AgentSessionClient>`, one process per provider per window with one session per chat. It starts on the first message, relaunches after a crash and resumes by saved ID, and stops on window close or quit (no idle timeout; discuss again at the end of step 19). Antigravity (`agy acp`, 19b) and Codex (`codex app-server`, not yet checked live) use it: Allow/Deny approvals, read-only auto-decline, Stop cancels one chat only, and a message sent mid-reply steers the running turn. Order: rest of 19d (Codex live check, then Claude), 19c skills behind modes, 19e suggested model, then 20 change review. Repo is icui/pre (origin, SSH).
- **Next** — Continue PLAN step 19d. First, if the human confirms, run one live Codex check in Pre with the real `codex app-server` (a chat that asks to run a command shows Allow/Deny, a second chat shares the process per `pgrep -fl 'codex app-server'`, a follow-up resumes the thread, Stop interrupts) and save any captured stream as a fixture. Then move Claude onto a persistent stream-json process per chat behind `AgentSessionClient` (Claude holds one session per process): start from `CodexAppServerClient` and `ClaudeChatAdapter`, with a fixture server first. It works when fixture tests show a follow-up written to the same stdin without a new launch, a crash restarting with `--resume`, and Stop interrupting one chat only.

**Needs human check**
- Codex on app-server with the real CLI: approval card for a command, Allow/Deny, Stop mid-turn, a message sent mid-reply (`turn/steer`), follow-up after relaunch (`thread/resume`) and the signed-out failure. Only the fixture server and the earlier live approval recording cover these.
- Antigravity steering with the real `agy`: send a message while a reply is thinking or running a tool. Confirm it shows under the first one and the agent takes it into account. The live spike sent it too late to tell.
- The Antigravity picker shows only Gemini 4 Neon, Orchestrator (Neon) and Claude Opus 5.5, because `PreHiddenModels.antigravity` hides the other nine, including Antigravity Default. Confirm those switches are what you meant.
- Antigravity live chat in Pre, Stop mid-turn and Sign In… (`agy acp --login`). The signed-out reply is synthetic in the fixture.
- Codex real sign-in. Claude real sign-in, Deny and profile switching. See previous log entries for interaction checks.
- Prior UI checks carry forward for chat context and split placement, model picker feel, AFM3 ranking and preview, worktrees, terminal scrolling, keyboard input methods and appearance.

## Log

## Antigravity: late updates after Stop (step 19d) · 2026-11-27

- **Request** — Check a review comment: a stopped ACP prompt's late `session/update` could appear in the chat's next reply, because updates route by session. Valid (it was a known gap in the skill).
- **Changes** — `AntigravityACPClient.cancel()` sends `session/cancel` but leaves the turn unfinished until the prompt's `cancelled` answer; a setup reply after Stop sends nothing more. `AgentConnection` routes session-level updates to the oldest turn on the session, and a follow-up on a session with a stopped turn waits (`blocked`) until that turn ends, then prompts; Stop on a blocked or initializing turn just drops it. `fake-agy-server.sh` gained `late` (cancel answered 0.4 s later after a "Late from" chunk; a prompt arriving before then is answered after it). Updated the agent-sessions skill.
- **Verified** — `timeout 400 scripts/test.sh --filter "CodexChatAdapterTests|AgentConnectionTests|AntigravityChatAdapterTests"` passed 23 tests, including the new `lateUpdateOfAStoppedPromptStaysOutOfTheNextReply`. With `cancel()` temporarily finishing the turn at once (the old behavior), that test failed with "Late from" in the transcript; restored afterwards.
- **Note** — If an agent never answers a cancel, the chat's next message waits ("Working…") until Stop. Not seen with fixtures; check with real `agy` during the live steering check.
- **Next** — See Current state.

## Review fixes for Codex app-server (step 19d) · 2026-11-27

- **Request** — Check four review findings on the Codex app-server change. All four were valid.
- **Changes** — (1) `CodexAppServerClient`: Stop before the thread reply now sends no `turn/start`; the connection also drops a stopped turn that was still waiting for `initialize`. (2) `AgentSessionClient` gained `turnKey`; `AgentConnection` routes turn-scoped notifications to the turn they name, else the oldest turn without an id, and keeps `retiredTurns` so a stopped turn's late `turn/completed` is dropped; it no longer purges detached turns when a follow-up starts. The client also ignores lines naming another turn. (3) `item/permissions/requestApproval` answers with `{"permissions": requested, "scope": "turn"|"session"}` or `{"permissions": {}}` per the generated schema, including read-only and unrouted declines. (4) A failed `initialize` fails the turns and stops that process (generation bumped), so the next message relaunches; `initialized` is set only on success. `fake-codex-server.sh` gained `late` (interrupted completion delivered when the next `turn/start` arrives, before its reply) and `FAKE_CODEX_INIT_ERROR_ONCE`.
- **Verified** — `timeout 400 scripts/test.sh --filter "CodexChatAdapterTests|AgentConnectionTests|AntigravityChatAdapterTests"` passed 22 tests, including the new `stopBeforeTheThreadOpensStartsNoTurn`, `permissionsApprovalGrantsTheRequestedProfile`, `lateCompletionOfAStoppedTurnLeavesTheNextReplyAlone` and `failedInitializeRelaunches`. With the retired-turn check temporarily disabled, the late-completion test failed (reply ended as "Stopped."), then passed once restored. No app rerun; the UI path is unchanged.
- **Next** — See Current state.

## Codex on app-server (step 19d, part 4) · 2026-11-27

- **Request** — "Proceed with plan": move Codex onto `codex app-server`, one process per window like Antigravity.
- **Changes** — `AgentConnection.swift`: `ACPAgentConnection` became generic `AgentConnection<Client: AgentSessionClient>` (typealiases `ACPAgentConnection`, `CodexAgentConnection`), with `AgentClientStep`, `AgentProcessConnection` for the window's map, `AgentLaunchSpec.codex(executable:configProfile:)` and `.codexAppServer`. Stopped turns stay **detached** until their client is done, so Codex can send `turn/interrupt` once it learns the turn id. New `CodexAppServerClient.swift` (thread/start or resume, turn/start with model and effort, approvals as server requests, read-only declines, `turn/steer`, `turn/interrupt`, `error` retries, unauthorized → sign-in). `CodexChatAdapter` now takes the shared connection; the window passes Codex Approval Policy. The provider description says Codex shows Allow and Deny. Removed `fake-codex.sh` (exec), added `fake-codex-server.sh`. Updated settings descriptions, docs/help/08-chats.md, docs/TEMPORARY.md, the fixture README, the agent-sessions skill and PLAN row 19d. The offline schema came from `codex app-server generate-json-schema --out /tmp/codex-schema` (no account call).
- **Verified** — `timeout 400 scripts/test.sh --filter "CodexChatAdapterTests|AgentConnectionTests|AntigravityChatAdapterTests"` passed 18 tests: two Codex chats in one launch (`turn/start` ids 3, 103, 203; one `initialize`/`initialized`; `-c profile="work"`), a command approval declined (`{"id":0,…"decline"}`), read-only auto-decline with the read-only sandbox, Stop sending `turn/interrupt` for turn t2 only while the other chat continues, steering with `expectedTurnId`, crash → relaunch → `thread/resume`, missing binary, and the live recording replayed through the client. App: `scripts/build-app.sh`, `scripts/open-fixture-app.sh /tmp/pre-codex-check/server.json`, workspace `/tmp/pre-codex-check/ws`. ⌘K "Hello from chat one" and "Hello from chat two" were answered by pid 7589 (`fake-7589-1`/`-2`). "Please run it" showed the "Run this command?" card with Deny/Allow and the needs-you badge; a CGEvent click on Allow gave "Answered accept.". "wait for me" then Stop ended "Stopped." with the process still up. ⇧⌘W left no fake-codex process. Quit Pre and verified exit.
- **Not done** — No live Codex call (needs the human's confirmation). Sandbox changes still start a fresh thread, although `thread/resume` accepts a sandbox.
- **Next** — See Current state.

## Drop the agent status caption (step 19d) · 2026-11-26

- **Request** — "I don't think the status message is useful."
- **Changes** — Removed the running/stopped caption under the composer, `runningAgents`/`refreshRunningAgents` (`ChatsUI.swift`, `WorkspaceWindow.swift`), `ACPAgentConnection.observeRunning` and its test check. Recorded the drop in PLAN row 19d and the skill, and removed it from docs/help/08-chats.md. Steering is unchanged.
- **Verified** — `swift build`; `timeout 300 scripts/test.sh --filter AgentConnectionTests` passed. No app check, because the caption simply no longer appears.
- **Next** — See Current state.

## Agent status and steering (step 19d, part 3) · 2026-11-26

- **Request** — "Proceed with plan": show whether Antigravity's process is running, and send messages typed mid-reply as steering prompts.
- **Spike** — With the human's confirmation, ran `/tmp/agy-steer/driver.py` once. It started real `agy acp` (now 1.5.18) in `/tmp/agy-steer/work` and sent prompt 1 ("…numbers 1 to 40 in words…"), then prompt 2 ("Change of plan…DONE") about 1 s after the first chunk. The result was inconclusive: agy streamed the whole reply in one burst just before `end_turn`, so prompt 2 arrived after the turn had ended. Both prompts ended `end_turn`. Saved as `Fixtures/AgentSpike/antigravity-live-second-prompt.acp`. The offline `agy changelog` documents steering: a second prompt mid-turn joins the running turn.
- **Changes** — `ACPAgentConnection.observeRunning` and `steer(_:_:)` (`AgentConnection.swift`). `AntigravityACPClient.steer` uses ids 10–99 and ends the turn once every prompt is answered, and a refused steer becomes a warning (`AntigravityChatAdapter.swift`). `ChatTurnControl.onSteer`/`steer`/`canSteer` (`ChatAdapters.swift`). `ChatSession.steer` (`ChatSessions.swift`). In `ChatsUI.swift`, `runningAgents`/`refreshRunningAgents` and the composer caption show running or stopped, `sendChat` steers before it queues, and the Antigravity placeholder reads "Add to the reply". `fake-agy-server.sh` steers a waiting session, and `$sid…` was fixed to `${sid}…`. Updated docs/help/08-chats.md and the skill.
- **Verified** — `timeout 300 scripts/test.sh --filter 'AgentConnectionTests|AntigravityChatAdapterTests'` passed 9 tests, including the new `messageDuringReplySteersTheTurn` and the start/exit sequence `[true, false, true, false]`. App checks used `scripts/build-app.sh` and `scripts/open-fixture-app.sh /tmp/pre-agy-check/server.json`. In ws4, "Hello status" showed a green dot and "Antigravity is running for this window." "crash now" turned it gray: "isn't running. It starts with your next message and resumes this chat." "Back?" was answered by a new pid in the same session. ⇧⌘W left no fake-agy. In ws5, "wait for more" and then "Also say hi" during the reply gave the transcript wait → "Working in fake-3423-1…" → "Also say hi" → "Steered in fake-3423-1: Also say hi", with nothing queued. Quit Pre and verified exit.
- **Not done** — Live steering with the real `agy` (see Needs human check). Codex and Claude still queue.
- **Next** — See Current state.

## Drop the agent idle timer (step 19d) · 2026-11-26

- **Request** — "Drop the timer only, but add to the plan to discuss about this again at the end of step 19."
- **Changes** — Removed `AgentLaunchSpec.idleTimeout` and the idle stop from `ACPAgentConnection`. The process now stops only on window close or quit. Recorded a discussion point in PLAN rows 19d and 19c, to be raised before step 20 with Zed and VS Code as comparisons. Updated the skill, docs/help/08-chats.md and Current state.
- **Verified** — `swift build`; `timeout 300 scripts/test.sh --filter 'AgentConnectionTests|AntigravityChatAdapterTests'` passed 8 tests. No app check, because nothing visible changed.
- **Next** — See Current state.

## Shared Antigravity process (step 19d, part 2) · 2026-11-26

- **Request** — "Proceed to next step": the shared agent framework, starting with one `agy acp` process per window holding one session per chat.
- **Changes** — New `Sources/EditorCore/AgentConnection.swift`. `AgentLaunchSpec` describes a provider as data (binary, arguments, protocol, idle timeout). `ACPAgentConnection` keeps one process and sends `initialize` once. It routes replies by per-turn id blocks (`slot*100`) and updates and permission requests by `sessionId`. It opens each chat's session once, sends Stop as `session/cancel` with cancelled outcomes for pending approvals, fails running turns when the process exits and resumes by saved ID in the next one, and shuts down on idle. `AntigravityACPClient` gained `idBase`, `openRequest()`, `continueOpenSession()` and `cancel()`. `AntigravityChatAdapter` now runs turns on a connection. The window keeps `agentConnections` (`WorkspaceWindow.swift`, `ChatsUI.swift`), which `closeAllChats` shuts down on window close and on quit (`UnsavedChangesUI.swift`). New synthetic `Tests/EditorCoreTests/Fixtures/AgentSpike/fake-agy-server.sh` and `AgentConnectionTests.swift`. Updated the agent-sessions skill and docs/help/08-chats.md.
- **Verified** — `timeout 300 scripts/test.sh --filter 'AgentConnectionTests|AntigravityChatAdapterTests'` passed 8 tests. They covered: two chats sharing one launch, with the follow-up going straight to `session/prompt` (ids 3, 103, 203); an approval reaching its chat; Stop sending `session/cancel` while another chat continues in the same process; a crash relaunching and resuming the saved session; shutdown ending the process; and the recorded replay, signed-out and missing-binary tests. Then `scripts/build-app.sh` and `scripts/open-fixture-app.sh /tmp/pre-agy-check/server.json` (Antigravity binary `fake-agy-server.sh`) with workspace `/tmp/pre-agy-check/ws3`. ⌘K "Hello from chat one" and ⌘K "Hello from chat two" were answered by the same pid (`fake-98436-1`/`-2` in `.pre/chats/`), and `pgrep -fl fake-agy` showed one process. The follow-up "Follow up" was answered as reply 3 from 98436. Closing the window with ⇧⌘W left no fake-agy process. Quit Pre and verified exit. The human then checked the shared process with the real `agy`.
- **Not done** — The process status in the chat, and steering prompts (typed mid-reply messages still queue). A cancelled turn's trailing updates could reach the same chat's next turn, because routing is by session. The idle stop and the Stop button weren't exercised in the app.
- **Next** — See Current state.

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
