

## Model picker scroll edges · 2026-11-26

- **Request** — Address the cutoff at both ends of the picker and check the system app convention.
- **Changes** — In ChatsUI.swift the list runs between native safe-area bars with scroll-content margins. Added usage to the chats help topic and the layout pattern to the native-editor skill.
- **Verified** — Compared the toolbar and scroll area in System Settings and checked Apple's scroll view guidance. Ran `scripts/build-app.sh`, opened File → New Chat → model picker → Configure Models, inspected the top, scrolled partway and captured the native blur at both bars. Scrolled to the end in both modes. The final switch and Fixture row ended at y=810, above the fixed action at y=833. Quit Pre and verified exit.
- **Next** — Resume step 19b from Current state.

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

## Follow-up review of pre-19c fixes · 2026-11-28

- Checked the updated implementation. Remaining issues: ACP proceeds if plan mode is refused and offers Allow for unknown permission kinds; queue/retry resolves the current profile at dispatch; after the cancel grace period ACP can route late updates to the next turn; Claude session grants forward every suggested permission update without checking its destination.
- Verified: `timeout 120 scripts/test.sh --filter 'AgentConnectionTests|AntigravityChatAdapterTests|CodexChatAdapterTests|ClaudeChatAdapterTests|ChatSessionsTests'` passed 67 tests. Offline `codex app-server generate-json-schema --out <temporary directory>` confirmed the per-turn sandbox policy shapes. No live provider or UI exercise. Pre was closed.
- Next: Exercise a refused Antigravity Plan setter and ensure the prompt is withheld, then cover mode capture at Send, late ACP events after timeout and scoped Claude grants before 19c.

## Claude on a persistent process per chat (step 19d) · 2026-11-27

- **Request** — "Proceed with plan": after the Codex live check, move Claude onto a long-lived stream-json process.
- **Changes** — New `ClaudeSessionPool` (`Sources/EditorCore/ClaudeSessionPool.swift`) and `AgentLaunchSpec.claude` (`.claudeStreamJSON`): one process per chat, found by saved session ID; a follow-up with the same launch options is another `user` line on its stdin; other options, a crash or Stop relaunch with `--resume`. `ClaudeChatAdapter` uses it for interactive turns (the default) and keeps one-shot runs when approvals are off. The window keeps the pool in `agentConnections[.claude]` (`claudeSessions(executable:in:)`, `ChatsUI.swift`), shuts it down with the window, and closes a removed chat's process. Not built on `AgentConnection`/`AgentSessionClient` as Next suggested: Claude's control protocol isn't JSON-RPC and holds one session per process, so there's nothing to route. New fixture `fake-claude-server.sh`, tests `ClaudeSessionPoolTests`; renamed `hostPromptsAreAnsweredOverStdin` (stdin no longer closes after the result). Updated the agent-sessions skill, PLAN 19d and `docs/help/08-chats.md`.
- **Verified** — `timeout 400 scripts/test.sh --filter "ClaudeSessionPoolTests|ClaudeChatAdapterTests"`: 21 passed, including a follow-up on the same stdin with one launch and one `initialize`, a crash failing the turn and the next message relaunching with `--resume`, Stop ending one chat's process while the other chat's process (same pid) keeps answering, an approval answered on the chat's stdin, and a model change moving the session to a new process with `--model` and `--resume`. Fixture app (`scripts/open-fixture-app.sh /tmp/pre-claude-fixture/settings.json`, binary `fake-claude-server.sh`): "Hello" then "Again" in one chat answered "Reply 1 from 25140 …" and "Reply 2 from 25140 …" with one `fake-claude-server` process; after quitting Pre, none was left.
- **Note** — Stop kills the chat's process rather than sending the SDK `interrupt` control request, which is untested with 2.1.329. Claude doesn't steer; a message during a reply queues.

## Codex app-server live check (step 19d) · 2026-11-27

- **Request** — "Proceed with plan": the confirmed live Codex check in Pre (human confirmed the approval, sharing, steer, Stop and resume prompts with the confirm button).
- **Changes** — `CodexAppServerClient` honors `availableDecisions`: Deny sends `cancel` when `decline` isn't offered, and allow-for-session sends `accept` when `acceptForSession` isn't. The composer says **Add to the reply** for Codex while a reply runs (it steers, like Antigravity) (`ChatsUI.swift`). New fixtures `codex-appserver-live-session.jsonl/.stdin` and `codex-appserver-live-resume.jsonl/.stdin` (scrubbed; `account/*` lines removed), test `denyFallsBackToAnOfferedDecision`. Updated the agent-sessions skill, fixture README and `docs/help/08-chats.md`.
- **Verified live** (`codex-cli 0.171.0` via a logging wrapper, `build/Pre.app -PreSettingsPath /tmp/pre-codex-live/settings.json`, `approvalPolicy: untrusted`, folder `/tmp/pre-codex-live/ws`): "Run the shell command: touch probe.txt" showed the Run this command? card with Deny/Allow and a needs-you badge; a CGEvent click on Allow sent `accept`, `probe.txt` appeared and the reply finished. A second chat ("Say hi") used the same process (`pgrep` showed one `codex app-server`, two `thread/start`s). A story prompt plus "Change of plan: make the keeper a cat." 3 s later sent `turn/steer` (accepted) and the story starred a cat. Stop 3 s into another story sent `turn/interrupt`; Codex ended with `interrupted` and the chat showed "Stopped.". After quitting and relaunching Pre, "What file did you create earlier?" in chat 1 started a new process with `thread/resume` and answered `probe.txt`. The live approval offered no `decline`, so Deny wasn't clicked live. `timeout 400 scripts/test.sh --filter CodexChatAdapterTests`: 14 passed. Fixture app (`scripts/open-fixture-app.sh`, `fake-codex-server.sh`, prompt "wait please"): the composer read "Add to the reply". Pre quit and exited.
- **Note** — Transcript notices read "commandExecution: /bin/zsh -lc …" and "Allowed commandExecution: …", raw item type names; worth polishing with change review (step 20). `allowsSessionGrant` counts an execpolicy amendment as a session grant, but no UI shows a session button for Codex yet.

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

## Live checks of Codex and Antigravity gaps (step 19d) · 2026-11-27

- **Request** — The human asked whether the Claude live checks had also been done for Codex and Antigravity, then asked to run the missing ones (confirmed with the confirm button: eleven named prompts).
- **Verified live** (rebuilt `build/Pre.app`, logging wrappers `/tmp/pre-codex-live/codex-logged.sh` and `/tmp/pre-agy-live/agy-logged.sh` with `-PreSettingsPath`). Codex: a story stopped after 3 s (`turn/interrupt` → `interrupted`, before any text) and "Reply with one word: done" sent at once answered "done" on the same process; "Run the shell command: touch deny-probe.txt" offered no `decline`, and a CGEvent click on Deny sent `cancel`. The file wasn't created and the chat showed "Stopped.". Antigravity (agy 1.5.18): "Say hi" and "What did I just ask you?" on one process; a second chat ("Say hello") shared it with its own `session/new`; a story stopped after 3 s (`session/cancel` → `cancelled`) then "Reply with one word: done" on the same process answered "done" with no leftovers; in chat 2, `sleep 8 && echo finished` (Allow), with "Also say the word banana." sent 2 s into the command, gave one reply with "finished" and "banana". Agy answered the first prompt at once and the steered one after the reply. After quitting and relaunching Pre, "What was the first thing I asked you?" started a new process with `session/resume` and answered "Say hi". No agent CLI was left after quitting. New fixtures `antigravity-live-shared*`, `codex-appserver-live-stop-deny*` (scrubbed) and tests `liveSteeringAnswersTheFirstPromptFirst`, `liveStopThenDenyRecording` (both pass).
- **Note** — Antigravity streamed nothing within 3 s for the story, so its Stop landed in the thinking phase; the stopped reply had no partial text to leak. Same for Codex.

## Live Claude check on a persistent process (step 19d) · 2026-11-27

- **Request** — The human sent a Claude message and pressed Stop in their Pre, asked whether the behavior looked right, then asked to run the live check (confirmed with the confirm button: four named prompts).
- **Their run** — Claude's own transcript (`~/.claude/projects/-Users-ccui-Documents-pre/ac199b29-….jsonl`) showed the process ended on Stop and a new one started with `--resume` when they sent again. `build/Pre.app` was from 11:15, before the interrupt code, so that was the old kill-on-Stop behavior, working as designed. Rebuilt the bundle.
- **Verified live** (`claude 2.1.329` via `/tmp/pre-claude-live/claude-logged.sh`, `build/Pre.app -PreSettingsPath /tmp/pre-claude-live/settings2.json`, folder `/tmp/pre-claude-live/ws`): "Say hi" and "What did I just ask you?" ran on one process (pid 39125, one launch); the follow-up answered "You asked me to 'Say hi.'". A 400-word story stopped by a CGEvent click on Stop after 3 s sent `interrupt`. Claude answered with a success response, then late output and `[Request interrupted by user]`, then `result` `error_during_execution`. The chat showed the partial story and "Stopped.". "Reply with one word: done" went to the same pid and answered "Done" with no leftover text. After quitting Pre, no `claude -p` was left. Saved as `claude-live-persistent-stop.jsonl/.stdin` (scrubbed); new test `liveInterruptShapeMatchesWhatThePoolWaitsFor`; `fake-claude-server.sh` now mirrors the real interrupt reply. `timeout 400 scripts/test.sh --filter "ClaudeSessionPoolTests|ClaudeChatAdapterTests"`: 29 passed.
- **Note** — `system init` repeats before every message on the same process. Not seen live: Stop with an approval card open, an interrupt that reaches Claude while idle.

## Review fixes for Claude Stop by interrupt (step 19d) · 2026-11-27

- **Request** — Check four review findings on the interrupt-based Stop. Valid: 1 (Stop before `system init` left a process with no session ID that nothing could reach), 3 (approval requests during a stop, and cards open at Stop, went unanswered until the 5 s fallback), 4 (the deadline never restarted after Claude acknowledged). 2 was half valid: the interrupt was written after the lock, so the next message could reach stdin first and be interrupted. But the suggested fix (count a `result` only after the acknowledgement) would make every Stop of an already-finishing reply wait 5 s and kill, because the result comes before the acknowledgement and none follows. Fixed the ordering only.
- **Changes** — `ClaudeSessionPool.swift`: Stop without a session ID ends the process; denials for open approvals, then the interrupt, are written under the lock; during a stop, `system init` still sets the session ID, the interrupt's `control_response` restarts the deadline, and `can_use_tool` requests are denied. `fake-claude-server.sh`: `slow`, `ask` counts as waiting, `FAKE_CLAUDE_INTERRUPT_DELAY`. Tests `stopBeforeTheSessionIsKnownEndsTheProcess`, `stopDeniesTheOpenApprovalFirst`, `interruptResponseRestartsTheDeadline`. Skill updated.
- **Verified** — `timeout 400 scripts/test.sh --filter "ClaudeSessionPoolTests|ClaudeChatAdapterTests"`: 28 passed. Each new test failed with its fix removed (no session-ID guard; no denials; no deadline restart), and the file was restored after each. The ordering fix for 2 has no test (the race needs the result and Stop to cross).
- **Note** — Whether real Claude answers a stray interrupt sent while idle, and whether it resolves a pending `can_use_tool` itself on interrupt, are for the live check.

## Claude Stop by interrupt (step 19d) · 2026-11-27

- **Request** — The human asked whether Claude can stop without ending its process, then asked to build it before the live Claude check.
- **Changes** — An offline search of the 2.1.329 binary's strings found `interrupt` control-request handling (it aborts the running turn). `ClaudeSessionPool.cancel` now sends `ClaudeControlCodec.interruptRequest` and keeps the process. Output is ignored until the stopped turn's `result`, and a message sent meanwhile waits and then goes to the same stdin. With no `result` within `interruptGrace` (5 s, restarted by the response), the process is ended and the waiting message resumes in a new one (the previous path). `fake-claude-server.sh` answers `interrupt` (success, a late "Late from" delta, an error `result`; `FAKE_CLAUDE_IGNORE_INTERRUPT` to ignore it). Tests `stopInterruptsAndKeepsTheProcess` and `unansweredInterruptEndsTheProcess` replace the two kill-on-Stop tests. Help and skill updated.
- **Verified** — `timeout 400 scripts/test.sh --filter "ClaudeSessionPoolTests|ClaudeChatAdapterTests"`: 25 passed. With the wait for `result` temporarily removed, `stopInterruptsAndKeepsTheProcess` failed ("Late from" landed in the next reply); restored, the suite passed again. Not checked in the app: the Stop button path in the window is unchanged (it cancels the chat task).
- **Note** — The fake's reply to `interrupt` is a guess. The live Claude check must capture the real one: whether a `result` follows (and its subtype), and whether output arrives after the control_response.

## Review fixes for the Claude process pool (step 19d) · 2026-11-27

- **Request** — Check five review findings on `ClaudeSessionPool`. 1 (a replaced turn's stream never finished, because the old process left the table before `exited`), 2 (`close` skipped a process with a running turn), 3 (a message written to an idle process that had died but not yet reported its exit ended the turn silently) and 5 (a send right after Stop could launch `--resume` while the old process still held the session) were valid. 4 (idle processes never reaped) is intended: the idle timer was dropped at the human's request; now documented.
- **Changes** — `ClaudeSessionPool.swift`: replaced, stopped or closed processes stay in the pool as `stopping` until they exit; their running turn ends as cancelled at once; the session's next turn waits as `pending` and launches with `--resume` after the exit. `close` and `shutdown` end running and waiting turns too. A turn sent to a reused process that exits with no output relaunches with `--resume` and the same message. Handles are by turn serial. `fake-claude-server.sh` logs `exit <pid>` (EXIT trap) and gained `exit next`. Four new tests in `ClaudeSessionPoolTests`; skill updated.
- **Verified** — `timeout 400 scripts/test.sh --filter "ClaudeSessionPoolTests|ClaudeChatAdapterTests"`: 25 passed; the pool suite (9 tests, timing-based with 300 ms sleeps) passed again on a second run. `swift build` succeeded. The new tests weren't run against the previous code; by reading it, 1 and 2 would hang waiting for the stream to end and 5 would log the relaunch before the exit.
- **Note** — After Stop, the next message waits for the old process to exit (SIGTERM, up to the 2 s grace period) before relaunching.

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

## Review of fix for finding 1

Traced the working-tree diff with `git diff -- Sources/EditorCore/AgentConnection.swift Sources/Pre/ChatsUI.swift`. A second send reuses the busy connection when only skill roots differ. The next send after all turns finish adopts the new roots. Source review only.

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

## Remember pane locations for new sessions · 2026-11-29

- Fixed New Chat and New Terminal placement in `MainAreaState.swift`. Each session records its placement under the stable launcher ID so future sessions can reuse it. Updated workspace help.
- `timeout 150 scripts/test.sh --filter newSessionsReuseSavedSplit` passed for both commands, including reuse after focus changes and split recreation after encoding, decoding and removing old session IDs. `scripts/build-app.sh` produced the signed bundle.
- Opened a scratch workspace with saved pane locations in fixture mode. UI automation did not confirm session creation in those panes. Pre exited.

## Remember intentional pane placement · 2026-11-29

- The human clarified that a terminal expanding as other panes close must preserve the chosen split. MainAreaState now records placement on explicit drops and directional opens. Opening, navigating and expanding a popup can reuse a placement. A lone surviving pane can split again on the chosen edge. Updated the workspace help and DESIGN.
- Verified with `timeout 150 scripts/test.sh --filter 'MainAreaStateTests|renamedEntryKeepsItsPaneMemoryAndRecentSlot'`. All 20 tests passed, including the full-window case for chats and terminals. Built with `scripts/build-app.sh` and launched via `scripts/open-fixture-app.sh`. In a scratch workspace restored with one full-window file and a saved bottom terminal split, File › New Terminal kept the file above the new terminal. Confirmed the vertical split and preserved bottom edge in .pre/main-area.json. Quit Pre and verified exit.

## Open … In settings for every sidebar entry group · 2026-11-29

- Human asked to review the uncommitted New Terminal placement change and apply similar settings to all sidebar entries. Review found no issues that matter. Generalized `NewTerminalPlacement` to `EntryPlacement` plus `EntryPlacementGroup(kind:)` (`SettingsSchema.swift`), `MainAreaState.open(_:placement:)` (an already-shown entry is only focused), and `WorkspaceWindowModel.open(_:splitting:asConfigured:)` with `configuredPlacement(for:)`/`opensAsPopup(_:)`. Applied at sidebar row clicks (`openSidebarCommand`, Popup grows from the row), Go menu, unified input Sidebar matches, Projects file/folder opens, New Chat and New Terminal. Settings › Sidebar gets an Opening Entries section. Updated help 01/04/06, DESIGN and the native-editor skill.
- `swift build` succeeded; `timeout 240 scripts/test.sh --filter 'configuredPlacementPreservesLastUsed|builtInSchemaIsValid'` passed 2 tests. `scripts/build-app.sh` built the bundle; the Settings page itself wasn't seen (see Needs human check). Pre quit and confirmed exited.

## Configure New Terminal in Sidebar settings · 2026-11-29

- Added the Sidebar settings category, moved existing sidebar options there and added `sidebar.newTerminalPlacement`. New Terminal uses the chosen placement. An explicit directional open takes precedence. Full Area minimizes the other panes while their sessions and buffers stay available. Fixed choices preserve Last Used.
- Updated the terminal, workspace and settings help, DESIGN and the native-editor skill. `timeout 150 scripts/test.sh --filter 'configuredNewTerminalPlacementPreservesLastUsed|builtInSchemaIsValid'` passed both tests, covering all seven options and the settings schema.

## One Open … In setting per entry kind; remove Open Find Results In · 2026-11-29

- Human asked for every entry kind to be configurable on its own and for duplicate options elsewhere to be removed. Replaced `EntryPlacementGroup` with `SmartEntry.Kind.placementOrder`/`placementKey`/`placementTitle`/`placementDetail` (`SettingsSchema.swift`). Removed `find.openResultIn`, `FindResultOpenMode` and its test; `WorkspaceWindowModel.findResultPlacement` derives Find's default from Open Files In and `open(_:splitting:asConfigured:placement:)` takes an explicit placement. Find's hint, ⌥/⌘-click and hover buttons use `EntryPlacement`. No other setting duplicated placement (retention, visible counts and ordering do different jobs). Updated help 04/06, DESIGN, PLAN rows 12 and 16 and the native-editor skill.
- `swift build` succeeded; `timeout 240 scripts/test.sh --filter 'configuredPlacementPreservesLastUsed|builtInSchemaIsValid'` passed 2 tests (every kind has a descriptor). Not checked in the bundle: three earlier rounds couldn't reach the Settings view by coordinates.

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

## Refine plan redesign: step 19i, MCP-only, and linked Docs · 2026-11-29

- Reviewed the plan redesign against the human's four issues. Moved **Plan folder setting** from step 27 into step **19i** (right after 19h, before 19e) so this repo's plan can live in a committed folder (e.g. `docs/plan/`) before removing `PLAN.md`, `DESIGN.md`, `HANDOFF.md` and `docs/archive/`.
- Dropped the `pre plan` CLI in favor of **MCP-only** (`pre-mcp` bundled stdio MCP server in `Pre.app`): propose mode wired automatically into Claude (`--mcp-config`), Codex (`-c mcp_servers`), and Antigravity (`mcpServers`) so Read-only / Plan chats can read and propose without shell access; direct mode for external agents; in-process `EditorCore` for on-device AFM3.
- Chose Option 1 for supplementary design docs: keep long-form specs (`DESIGN.md`, `docs/archive/DESIGN-history.md`) as ordinary repo Markdown files linked from a **Docs** list in the plan store (linkable to steps, opened in a regular editor pane, exposed via `pre-mcp`), rather than shredding `DESIGN.md` into JSON or deleting it in 19i; also made all Plan pane sections editable in place in 19g.
- Added a standing **Zero backward compatibility** rule to `AGENTS.md` (symlinked by `CLAUDE.md`) forbidding any legacy format parsers, schema migrations, deprecated aliases, or repo-specific importers in `EditorCore`/`Pre`. Removed the Markdown/legacy `.pre/plan.md` importer completely from `19f` and `docs/plan-system.md`; this repo's one-time conversion happens outside the app in `19i`.
- Simplified undo/links/completion UX: in-memory session undo only (no persisted ops log; external `pre-mcp` writes stamp `updatedAt`/`updatedBy` and reload via the folder watcher), `stepID` stored on local `ChatArchive` metadata rather than inside plan JSON (with optional `stepIDs` on Docs/Decisions/Log), and a quiet secondary action for proposing step completion after a delegated turn.
- Updated `AGENTS.md`, `PLAN.md` (19f–19i, removed 27), `docs/plan-system.md`, and `HANDOFF.md`. No code changed.


## Review of 119b973 · 2026-11-30

- Reviewed the last commit on request using `git show -1` and traced Move Plan, Delete Plan and proposal discovery in PlanStore.swift and PlanUI.swift. Found three issues listed in Current state. Static review only. Quit Pre and verified `pgrep -x Pre` returned no process.

## Check of b666cc7 · 2026-11-30

Reviewed the three reported Move Plan cases in PlanUI and PlanStore. Ran `timeout 120 scripts/test.sh --filter 'deletePlanPreservesUnrelatedFiles|movePlanInLinkedWorktreeCarriesProposals|branchSwitchFollowsCommittedPlanLocation'`. All three passed. Checked the UI setting reset by inspection. Pre was closed. Next remains as above.

## Check of 43a1397 · 2026-11-30

Reviewed model commands on request. Traced command generation, catalog refresh and provider recall in UnifiedMatches.swift, ChatsUI.swift and ChatSessions.swift. Reusing an older chat leaves the newer chat’s model as the provider choice. Visible Default options have no command. A fresh Pre profile has no named Codex commands until the composer loads the local catalog. Findings are from code inspection. Pre exited.
Verification: `timeout 120 scripts/test.sh --filter NewChatCommandTests` passed both tests. `pgrep -x Pre` returned no process.

## Chat command review fixes · 2026-11-30

Addressed all three findings on 43a1397. ChatSessions and ChatArchive track model use across sends, model and effort changes, and restoration. UnifiedInputBox refreshes the local Codex catalog on search focus. UnifiedMatches includes visible Default models. Updated docs/help/08-chats.md.

Verification: `timeout 180 scripts/test.sh --filter "NewChatCommandTests|ChatArchiveTests"` passed 7 tests. `timeout 240 scripts/build-app.sh` built and signed the app. Opened a scratch workspace through the fixture launcher with an empty Pre Codex catalog override. Before opening a picker, ⌘L → New Chat with Codex GPT-6.2-Sol and then New Chat with Codex Default each opened a chat whose model button matched the requested choice. Provider recall and archive restoration were checked in EditorCore. Next remains in Current state.

Follow-up (human request): the Default model command is always titled `New Chat with <Agent> Default` (`NewChatCommand.title`), not the CLI's wording such as "Default (recommended)". `timeout 240 scripts/test.sh --filter NewChatCommandTests` passed (2 tests). Not rechecked in the app.

Follow-up: Default commands still list only when Default is visible in the picker (Configure Models…). Showing them regardless was tried and reverted at the human's request, for consistency with other models.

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

## Review of the plan redesign and code cleanup · 2026-11-29

- Reviewed commits 91da850 and 90aa0af. The 19f completion check requires editing decisions, docs and log entries in the app, while 19g introduces those controls. Move that UI check to 19g. Removed the obsolete promise in DESIGN.md that Settings reads shortcut maps.
- `timeout 180 scripts/test.sh --filter 'MainAreaStateTests|ChatArchiveTests|SettingsTests|CommandRegistryTests'` passed 50 tests. Reviewed the UI paths in source.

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
