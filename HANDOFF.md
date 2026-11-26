# Implementation handoff

## Current state

About 3 KB: what the next agent needs today. Durable findings go in `.agents/skills`, decided design in DESIGN.md, history in the log and `docs/archive/HANDOFF.md`.

- **Done** — Steps 1–16 complete; Step 17 (Chats & AFM adapter) **part 1 done** (committed through `f1f325a`): chat entries, chat view, fixture + on-device adapters, Help passages. Part 2a **chat profiles done** (`8335bee`). Part 2b Find/Problems attachments (`0743878`), 2c intent-preview chat target (`4186a37`), 2d project plan (`c828128`), follow-ups (`9ff3963`), 2e chat persistence (uncommitted) — **step 17 complete**. Then `18` Claude Code → `19` Codex → `19b` Antigravity → `20` Orchestration. Repo `icui/pre` (`origin`, SSH).
- **AFM3 (Step 16)** — `InterfaceIntelligence.swift`, `AFM3Intelligence.swift` (curated / AFM3 / fixture providers). Surfaces: sidebar smart boost (deferred while `heldSidebarOrder != nil`), unified-input Intent Preview (Tab or 180 ms auto-trigger `intelligence.intentAutoTrigger`, confirm before acting), Find in Files proposals + bounded reordering. Details in the interface-intelligence skill.
- **Terminal, Tasks & Worktrees (13–15)** — Vendored SwiftTerm (`Vendor/SwiftTerm`); terminals ⌘J/⌃`; tasks `.pre/tasks.json` + global, Problems ⇧⌘M; Worktrees entry (`WorkspaceRegistry` one window per main folder).
- **Help** — In-window `UserGuide` entry from bundled `docs/help/` (copied to `Help/`); update the matching topic with user-facing changes. Chats get passages via `HelpContextSelector`.
- **Manual chat context** — Add to Chat on editor, sidebar files, Find matches, Problems, terminal sessions/history and build runs. Saved terminals share a collapsed Terminal History group in the composer. Esc releases chat composer focus and keeps the draft. Composer + picks snapshots or searches files without a footer hint. Add future actions inside the centered group in `ChatsUI.swift`; the picker uses `.paneTextField()`. Optional AFM suggestions are in PLAN step 25.
- **Chats (Step 17 part 1)** — `ChatSessions.swift` (`ChatSession`/`ChatSessions`, badge mapping, queue, `ChatSegment` fences), `ChatAdapters.swift` (`ChatAdapter`, `FixtureChatAdapter`, `OnDeviceChatAdapter` streaming snapshots→deltas, `ChatPromptBuilder` bounded to `contextSize` − 1024 reply tokens, ¼ reserved for history), `HelpContext.swift` (`HelpContextSelector`: needs a title/heading word hit and score ≥ 4). App: `ChatsUI.swift`; sidebar **Chat** launcher (shown while no chat is active, like Terminal), File › New Chat ⌘K (global scope; terminal ⌘K stays Clear Screen); chats open split right of a focused file (`DefaultLocation`). Profiles (`ChatProfiles.swift`): built-in Ask/Plan/Fixture + `agent.chatProfiles` (objectList, workspace scope; same name replaces a built-in), default `agent.chatProfile`; composer menu switches profile (same provider only after the first message); Plan profile replies are saved by `ProjectPlan` to `.pre/plan.md` (Plan entry, `PlanUI.swift`). Chats persist per folder in `.pre/chats/<n>.json` (`ChatArchive.swift`). × / ⌘W ends or resets what a view shows (`ViewCloseAction`; asks only for running or unsaved work); − minimizes; popups only dismiss.
- **Next** — PLAN step 18 (Claude Code adapter): add a `claude` `ChatProvider` implementing `ChatAdapter` over the process runner and `ClaudeEventParser`, tested only with recorded fixtures/fixture scripts (never automated live prompts); store the CLI session ID in `ChatArchive` (bump `version`) for `--resume`. Works when `scripts/test.sh` replays a recorded Claude stream into a chat transcript and, in `build/Pre.app`, a Claude profile chat shows a missing-login button when signed out.
- **Temporary items** — `docs/TEMPORARY.md` lists prototype menus, the Fixture chat profile (kept for now, human 2026-11-25), debug/test defaults and migration code; AGENTS.md requires adding new ones there.
- **Policies & Toolchain** — Never run automated prompts through `claude`/`codex` CLIs (on-device AFM3 is fine). Keep builds in `build/Pre.app`; quit Pre before `open build/Pre.app` and at task end. Numbers before pictures, cropped captures, max 3 visual rounds. Sidebar icons gray; color = state; springs bounce 0; unified 3-level `PaneSurfaces.swift`; bundle ID `dev.ccui.pre`, `"Pre Local Signing"`, target macOS 26; macOS 27.2.1, CLT, Swift 6.4.2, SDK 27.2 (no `@State`, `@Entry`, `#Preview`, SwiftPM plugins, or Metal).

**Needs human check (carried forward; details in log)**
- Step 17 profiles: Settings › Agents › Chat Profiles Add Profile / Customize / edit fields / remove (writes `agent.chatProfiles`); a custom profile's instructions changing an on-device reply.
- Step 17 part 1: chat view light/dark look, streaming scroll feel, New Chat with Selection pill (`Math.swift:1–3`) from a real editor selection, swipe-left on chat rows.
- Step 16 (AFM3): light/dark polish of Intent Preview, Settings `PreSettingProposalBanner`, Find `PreFindProposalBanner` & `Relevance` toggle/reasons; sidebar hover deferral feel.
- Steps 10–15: light/dark unified pane surfaces & lighter inputs, Worktrees/Merge/Cherry-Pick, swipe/hover feel, slim terminal scroller, IME/dead keys, real remotes, disk sync with agents/Git.

## Log

## Step 17 follow-up · Escape releases chat focus

- Routed Escape in ChatView through the workspace Escape handler and updated chat help.
- Verified with `scripts/build-app.sh` and `open build/Pre.app`. Pressed ⌘K, typed “draft”, and pressed Esc. Accessibility reported the field changed from focused to unfocused and retained “draft”. Quit Pre and confirmed it exited.
- **Next** — Continue PLAN step 18 from Current state.

## Step 17 follow-up · Add Context file list

- Removed the redundant typing hint below file results in `ChatContextPicker.swift` at the human’s request. Verified its removal with `rg -i 'type to narrow the file list' Sources` (no matches).
- **Next** — Continue PLAN step 18 from Current state.

## Step 17 follow-up · Group saved terminals in Add Context

- **Request** — Repeated shell names crowded out the other attachment choices.
- **Changes** — ChatContextPicker groups archived terminals behind a collapsed disclosure. Rows and new attachment pills identify the working folder, close timestamp and recorded command when available. Updated chat help.
- **Verification** — `scripts/build-app.sh` built and signed the bundle. Opened a scratch workspace with 20 saved terminals and a new chat. The scripted accessibility check could not confirm the disclosure interaction.
- **Needs human check** — Open chat +, expand Terminal History, and select a session by its folder and closing time.
- **Next** — Continue PLAN step 18 as described in Current state.

## Step 17 follow-up · Terminal and build context

- **Request and changes** — Attach terminal and build output through the composer picker or sidebar Add to Chat. ChatContextPicker snapshots the newest 12,000 characters and supports archived terminal output. Added attachment kinds, pill icons and chat help.
- **Verification** — `scripts/test.sh --filter '[Cc]hat'` passed 29 tests. `scripts/build-app.sh` built the signed bundle. The new menu interactions were not exercised.
- **Next** — Continue PLAN step 18 as described in Current state.

## Step 17 follow-up · Chat composer alignment · 2026-11-25

- **Request and changes** — Prevent recurring composer alignment drift and lighten the context search field. In `ChatsUI.swift`, `composerActions` centers all controls in one row beside the growing message. In `ChatContextPicker.swift`, the search uses the shared pane text field style.
- **Verification** — Ran `scripts/build-app.sh`, opened the bundle and pressed ⌘K. Accessibility frames for the single-line field, +, Profile and Send all centered at y=888 pt. After two ⌥Returns the field grew from 16 to 48 pt and the controls stayed centered at y=888. Opened + and inspected the dark search field and focus border in a cropped capture. Quit Pre and verified exit.
- **Note** — Put future composer actions in the shared actions group. Stop uses the group too; its running state was not separately exercised.
- **Next** — Continue PLAN step 18 from Current state and verify the fixture stream and signed-out UI.

## Step 17 follow-up · Manual chat context · 2026-11-25

- **Request and changes** — Add source-side Add to Chat and a composer context picker. Routing in `ChatsUI.swift` preserves draft text, opens a draft if no chat is active, and offers active chat titles when several are available. `ChatContextPicker.swift` uses the quick-open file scan, editor selection snapshots, Find, Problems and earlier attachments. Source actions live in FileBuffer, SmartEntrySidebar, FindInFilesView and TaskViews. Usage is in `docs/help/08-chats.md`.
- **Verified** — `scripts/test.sh --filter '[Cc]hat'` passed 29 tests. `scripts/build-app.sh` signed the bundle. Opened a scratch folder in `build/Pre.app`, used the Fixture profile, attached Example.txt from + and sent it. Changed the disk file, chose Use Again and sent a follow-up. Both archived messages contained the original text. Searched for the changed text in Find, used the match’s Add to Chat, and observed a removable Example.txt:1 in the current empty draft. Quit Pre and verified exit with `pgrep -x Pre`.
- **Coverage** — Editor, sidebar file, Problems and multiple-target menu paths compiled but were not individually exercised.
- **Note** — AFM context suggestions belong to step 25 and require explicit selection. Main-file picks take current buffer contents when available. Reuse takes the stored snapshot.
- **Next** — Start PLAN step 18 with the Claude adapter and session archive changes specified in Current state. Verify a recorded stream and the bundled app’s signed-out UI.

## Step 17: Chat persistence · 2026-11-25

- **Request** — Proceed with step 17 (remaining: persist chats per workspace).
- **Changes** — New `Sources/EditorCore/ChatArchive.swift` (`.pre/chats/<n>.json` per chat: title, provider, profile, messages + attachments, finished, `interrupted`; `load`/`save`/`delete`/`sync`); `ChatMessage` is `Codable`; `ChatSessions.restore` (numbers new chats after restored ones). App: `ChatsUI.swift` `restoreChats(main:)` (called from `open(main:)` before the area restores) and `saveChats()`; `WorkspaceWindow.swift` saves on a 1 s debounce of `$chats` and on window close; `applicationWillTerminate` saves every window. Empty never-sent chats aren't written. Tests `ChatArchiveTests` (3). Help `08-chats.md` › Saved chats; agent-sessions skill.
- **Verified** — `scripts/test.sh --filter "ChatArchive|ChatSessions"`: 18 passed. In `build/Pre.app` with `-NSQuitAlwaysKeepsWindows YES` on `/tmp/chat-scratch`: ⌘K, "What is a closure in Swift? One sentence." → AFM3 reply; `.pre/chats/1.json` written with both messages; ⌘W → file gains `finished`; quit, relaunch → window restored, sidebar shows the past chat below the separator with the Chat launcher, clicking it shows the full transcript (capture `build/screenshots/chat-restore.png`).
- **Untested in app** — Quitting mid-reply (the "Stopped when Pre quit." notice is unit-tested only); removing a past chat deleting its file (unit-tested).
- **Note** — Composer drafts, queued follow-ups and unreviewed-edit state aren't saved. Every save touches `.pre/` under the main folder, which triggers `refreshGit` via the watcher (as plan saves do); the 1 s debounce keeps that rare.

## Step 17: Plan follow-ups (Guide passages, Delete Plan, restoration check) · 2026-11-25

- **Request** — Commit (done: `c828128` Step 17: Project plan), then fix the reproducible open issues.
- **Changes** — `HelpContext.swift`: `asksAboutPre` gate, so only a question (question word or `?`) or a message naming Pre gets a Guide passage. `PlanUI.swift`: **Delete Plan…** in the Plan view (asks first, removes `.pre/plan.md`); `reloadPlan` removes the Plan entry and views when the file disappears (here or on disk). Help `08-chats.md`; native-editor skill (restoration timing).
- **Verified** — `scripts/test.sh --filter "ChatSessionsTests"`: 15 passed, including new `instructionThatSharesWordsWithTheGuideGetsNoPassage` (the recorded "Plan a small notes app: … editing a note, and search." now gets nil; "explain how chat profiles are stored" still gets 08-chats). In `build/Pre.app` on `/tmp/plan-scratch`: Delete Plan… → Delete → `plan.md` gone, Plan entry and view gone; writing `plan.md` from the shell → `Plan, Next: First` appears; `rm` → entry gone. Restoration with `-NSQuitAlwaysKeepsWindows YES`: open folder, wait 6 s, quit, relaunch → `plan-scratch` restored.
- **Not fixed** — Restoration losing the folder: not a bug (no flag = macOS closes windows on quit; with the flag it failed only when quitting seconds after opening). The once-missing Save as Project Plan bar: not reproduced.

## Step 17: Project plan · 2026-11-25

- **Request** — Commit (done: `0743878`, `4186a37`) and proceed with step 17: draft and save a project plan, see the next step after reopening, start a step in a chat.
- **Changes** — New `Sources/EditorCore/ProjectPlan.swift` (parse a Plan reply or `.pre/plan.md`, `markdown`, `load`/`save`, `nextStepIndex`, `delegationPrompt(for:)`); `SmartEntry.Kind.plan`, `SmartEntry.plan(nextStep:)` (persistent, detail "Next: …", grouped with chats). New `Sources/Pre/PlanUI.swift` (`reloadPlan` on open/watcher/disk change, `savePlanFromChat` asks before replacing and keeps status by title, `setPlanStep`, `startPlanStep`, `revisePlanInChat`, `PlanView`). `ChatsUI.swift`: **Save as Project Plan** bar under a finished plan-shaped reply ("Saved as the project plan · Show Plan" once saved); Plan entry leads the chat rows. `MainArea.swift` routes `.plan`. Tests `ProjectPlanTests` (6). Help `08-chats.md` › Plan your project; agent-sessions skill.
- **Verified** — `scripts/test.sh --filter "ProjectPlan|ChatSessions|ChatProfiles|ViewClose|DynamicSidebarOrder|Keybindings"`: 33 passed (one test is the live AFM3 reply: fenced, bold labels, per-step blockers). In `build/Pre.app` on scratch folder `/tmp/plan-scratch` with AFM3: Plan profile, "Plan a small notes app…" → bar "Save as Project Plan · 3 steps · no blockers" → `.pre/plan.md` written, sidebar `Plan, Next: Set up file structure`; Plan view shows goal/steps/blockers; Start in Chat on step 1 → composer has step + "done when" + goal, file shows `[~]`; quit and reopen the folder → Plan entry still shows the next step; clicking step 1's circle → `[x]`, Next moves to step 2; Revise in Chat → Plan chat with `plan.md` pill.
- **Outstanding** — On the first try the Save bar didn't appear under an identical-looking reply; a rebuild and retry showed it, and I couldn't reproduce the miss. The Help selector attached "Editing files › Find and replace" to the notes-app planning question, and the model then wrote Pre shortcuts into the plan's "done when" lines (HelpContextSelector false positive, pre-existing). Relaunched windows came back without their folder this session (check whether this is restoration without `-NSQuitAlwaysKeepsWindows`). No way to delete a plan in the UI (delete `.pre/plan.md`).
- **Needs human check** — Plan view light/dark look and spacing; whether Start in Chat should send immediately instead of filling the composer.

## Step 17: Chat messages as an intent preview target · 2026-11-25

- **Request** — Continue step 17 (part 2: intent preview `chatMessage` target).
- **Changes** — `Sources/EditorCore/InterfaceIntelligence.swift`: `IntentCandidateChat`, `IntentPreviewRequest.availableChats` (in the cache key), `IntentAction.chatMessage(message:chatID:)`, `RawIntentProposal.Kind.chatMessage`; the validator sends the typed text unchanged, matches `targetID` to an active chat by id or title, else proposes a new chat ("Ask in Chat" / "Send"). `AFM3Intelligence.swift`: rule 7 and a `Chats:` list in the prompt. App: `makeIntentPreviewRequest` passes active chats; `confirmIntentPreview` opens and sends to the chat (restoring that composer's draft) or calls `newChat(prompt:send:)`; popover symbol. Help: `07-on-device-intelligence.md`, `08-chats.md`. Skill: interface-intelligence.
- **Verified** — `scripts/test.sh --filter "InterfaceIntelligence"`: 12 passed, including new `chatMessageIntent`. In `build/Pre.app` on this repo with AFM3, reading the suggestion through AX: the 10 earlier scenarios keep their kinds; "explain how chat profiles are stored" → Ask in New Chat, Return → chat created, on-device reply streamed; "in the explain how chat profiles are stored chat, ask which scope wins" → Send to that chat, Return → second message and reply in the same chat, no new entry.
- **Note** — "run the test suite" proposes Build Pre here (task is "Test EditorCore"); pre-existing, not addressed.
- **Needs human check** — whether chat suggestions now win too often over Find for code questions in daily use.

## Step 17: Find results and Problems as chat context · 2026-11-25

- **Request** — Proceed on step 17 (part 2, first item: Find results and Problems as attachments).
- **Changes** — `Sources/EditorCore/ChatSessions.swift`: `ChatAttachment.findResults(_:results:wasTruncated:limit:)` (search line with options, then each file's matched lines; stops at `textLimit` and says how many files it left out) and `.problems(_:configurationErrors:limit:)` (`path:line:col: severity: message [task]`, tasks.json errors then errors before warnings). `Sources/Pre/ChatsUI.swift`: `activeChatContext()` (⌘K attaches Find results or Problems when that view is focused, else the editor context), `findChatContext()`, `problemsChatContext()`. **Ask in Chat** buttons in `FindHeaderControls` (`FindInFilesView.swift`) and the Problems header (`TaskViews.swift`). Help: `docs/help/08-chats.md`.
- **Verified** — `scripts/test.sh --filter "ChatSessions|ChatProfiles"`: 20 passed, including new `findResultsAttachmentListsMatchedLinesAndBoundsFiles` and `problemsAttachmentPutsErrorsFirst`. In `build/Pre.app` on this repo: Find popup, query `ChatAttachment.problems`, click Ask in Chat → popup closes, New Chat opens right of the file with the pill `Find “ChatAttachment.problems”`.
- **Untested** — Problems › Ask in Chat and ⌘K from a focused Find/Problems view in the app (no problems present; scripted keystrokes land in the unified input box rather than the Find field — click the field first). Note: a full `scripts/test.sh` ran >10 min this session and was stopped; run it once unattended to see whether it is just slow or hangs.

## Chat composer text centered · 2026-11-25

- **Request** — Commit (done: `8335bee` Step 17: Chat profiles, `536cf81` Temporary items list), then fix text no longer vertically centered in the chat input box.
- **Changes** — `Sources/Pre/ChatsUI.swift`: the composer row stays bottom-aligned, but the field gets `minHeight` and the profile menu, Stop and Send get `height` of `ChatView.rowHeight` (28 pt). Before, a ~17 pt text line bottom-aligned beside the ~24 pt Send icon put the text and menu label about 3 pt below the bar's middle.
- **Verified** — In `build/Pre.app`, File › New Chat, cropped capture of the composer: placeholder and Send icon centers now within ~1 pt of the bar's middle (were ~3–4 pt low). Typing three lines (⌥Return) grows the field upward with the menu and Send at the bottom.
- **Needs human check** — With several lines, Send sits ~5 pt above the last line's middle; say if it should line up with the last line instead.

## Temporary items list · 2026-11-25

- **Request** — Asked whether a document tracks temporary items such as the Prototype menu; then: keep the Fixture chat profile for now and document it with every other temporary item.
- **Changes** — New `docs/TEMPORARY.md`: visible items (Prototype › Sidebar Contents and Group Separator, Fixture chat profile), launch arguments/defaults (`PreSidebarFixture`, `PreIntelligenceFixture`, `PreSwipeDebug`, `PreSwipeDisabled`, `PreAnimationScale`, `PreFindDebug`, `PreSettingsDebug`, `PreIntelligenceDebug`), the legacy UserDefaults migration in `SettingsManager.swift`, and `PRE_LIVE_AFM3`. Each has a Keep / Hide / Remove plan. AGENTS.md (CLAUDE.md links to it): new rule to list temporary additions there in the same step.
- **Verified** — Found by grepping `Sources`, `Tests` and `scripts` for `UserDefaults` keys, environment variables, `NSLog`, TODO/temporary comments and `Prototype`. A `PreChatClose` stack-trace log seen in `/tmp/pre.log` came from an older build and is not in the current source.
- **Needs human check** — Confirm Gap with Line as the sidebar separator so the other styles and that Prototype item can go.

## Step 17 part 2a · Chat profiles · 2026-11-25

- **Request** — Proceed on step 17 (first remaining item: profiles in settings).
- **Changes** — `Sources/EditorCore/ChatProfiles.swift` (`ChatProfile`, built-in Ask / Plan / Fixture, `ChatProfiles` parsing `agent.chatProfiles` with problems, `defaultProfile`, `choices(for:)`, `settingValue`). `ChatSession.profile` + `select(_:)` (provider locked after the first message), `ChatMessage.profile`, row detail shows the profile unless Ask/Fixture. `ChatTurnRequest.profile`; `ChatPromptBuilder.instructions(for:)` appends profile instructions (also counted in the budget). Settings: `agent.chatProfile` (string) and `agent.chatProfiles` (objectList), both workspace scope; `ChatProfilesSection` in Settings › Agents (Customize built-ins, Add Profile, inline name/provider/summary/instructions editor with 500 ms debounced writes, remove). `WorkspaceWindowModel.chatProfiles` reloads with settings; profile problems join `settingsProblems`. Composer menu lists profiles with summaries plus Edit Profiles… (`showSettings(focusKey:)`). Empty chat state shows profile · provider and summary. Help: `08-chats.md` Providers → Profiles.
- **Verified** — `scripts/test.sh --filter "ChatProfiles|ChatSessions|Settings"`: 30 passed (new `ChatProfilesTests`: built-ins, custom append/replace/problems, round-trip, default by setting and availability, switch locked after first message, instructions join). In `build/Pre.app`: File › New Chat showed "Ask · On-Device Model" with an Ask menu; the menu listed Ask, Plan, Fixture with summaries and Edit Profiles…; picking Fixture switched the empty state; Edit Profiles… opened Settings › Agents with Chat Profiles at the top. Did not click Add Profile (would write the human's global settings).
- **Note** — Plan profile output shape is the contract for plan saving (next sub-steps). CLI providers (steps 18–19b) add `ChatProvider` cases; profiles with unknown providers are reported, not dropped silently.

## Sidebar limits for commits and past chats · 2026-11-25

- **Request** — Asked why only recent files and past terminals had sidebar limits (commits were a hardcoded `git log -5` from step 6, and past chats were unlimited). Then: make commits and past chats configurable, both defaulting to 3.
- **Changes** — New settings `sidebar.visibleRecentCommits` (0–20, default 3) and `sidebar.visiblePastChats` (0–100 or Unlimited, default 3) in `SettingsSchema.swift`, with steppers in Settings › General › Sidebar (`SettingsView.swift`). Git now loads `SettingKey.loadedCommitCount` (20) commits (`GitWorkspace.swift`) so ⌘L can find older ones. `DynamicSidebarOrder.sorted` keeps the first N rows of `.history`, `.commits` and `.chats` in input order (newest first), not by activity. `ChatSessions.sidebarEntries` lists past chats newest finished first. Active chats are persistent, so the limit never hides them. Limits passed from `SidebarCloseUI.swift`. Help: `06-settings.md` (new Sidebar section).
- **Verified** — `scripts/test.sh --filter "DynamicSidebarOrder|commitAndPastChat|pastChatsList|ChatSessions|Settings|Sidebar"`: 69 passed, including new `commitAndPastChatLimitsKeepTheNewest` and `pastChatsListNewestFinishedFirst`. `scripts/build-app.sh`, opened `/tmp/precommits` (6 commits): AX sidebar showed Commit 6, 5, 4 only; ⌘L "Commit 1" listed the commit. Quit Pre (`pgrep -x Pre` empty).
- **Untested in app** — The past-chat limit with real finished chats (unit tests only).
- **Note** — Commits have no Unlimited option, because the sidebar can only show what Git loads (20).

## Step 17 · Closing any view ends or resets its entry · 2026-11-25

- **Request** — Commit `34a2323`, then make × / ⌘W consistent for every sidebar item: persistent views reset to their initial state, tasks terminate.
- **Changes** — `ViewCloseAction` (`Sources/EditorCore/ViewClose.swift`, tests `ViewCloseTests`): unsaved → Save/Discard; terminal → end; chat → finish; configured task → stop + clear (`resetConfiguredTask`, entry stays); ad-hoc run → end; home/folders/Changes/Worktrees/Find/Problems/Settings/Help/task editor → reset; files, past chats/terminals, launchers → close view. `requestCloseView` dispatches on it (`UnsavedChangesUI.swift`) with `resetViewState`: new explorer (`resetExplorer`), commit message/options cleared, `WorkspaceFindState.reset()`, `SettingsViewState.reset()`, Guide filter/selection, `TasksEditorState.reset()` (drafts ask Save/Discard/Cancel first), worktree sheet closed unless creating. Problems' filter is view-owned and already resets. Popups still only dismiss (× is their Esc). Help: `01-workspaces.md`, `04-terminal-and-tasks.md`.
- **Verified** — `scripts/test.sh`: 378 passed. Live on `/tmp/pre-scratch` (task `Wait` = `sleep 60`): running task ⌘W → Terminate sheet → process gone, row back to **Run Wait**; explorer with `sub` selected (b.txt column) ⌘W → reopened collapsed; Find expanded to a view with results ⌘W → reopened empty. Quit Pre.
- **Note** — Swipe-left/context-menu Hide still only hides (⌘Z restores exactly), it doesn't reset. Find and other ⇧⌘ entries open as popups first; ⌘W there dismisses.
- **Needs human check** — Settings, Changes (commit message cleared), User Guide and task-editor Save/Discard prompt on close; whether popups' × should also reset.
- **Next** — See Current state.


## Step 17 · Closing chat and terminal views ends them · 2026-11-25

- **Request** — Commit the swipe change (`f1f325a`). Then, since × and − did the same thing and an unsaved file's close really closes it, make × / ⌘W on a chat or terminal view end it.
- **Changes** — `requestCloseView` (`UnsavedChangesUI.swift`): a live terminal → `confirmTerminate` then `closeTerminal` (becomes a past terminal); an active chat → new `confirmStopChat` (`ChatsUI.swift`, asks only while a reply runs) then `finishChat` + `closeView`. Past chats, past terminals and the launchers just close the view. The context-menu close on a running chat now asks too (`closeFromSidebar`). − (Minimize to Sidebar) is unchanged. Help: `01-workspaces.md`, `04-terminal-and-tasks.md`, `08-chats.md`.
- **Verified** — `swift build`; live in a fresh `build/Pre.app` on `/tmp/pre-scratch`: idle terminal ⌘W → ended, Terminal entry back, past `zsh` row; `sleep 60` then ⌘W → "Terminate the running process in “zsh”?" sheet, Cancel kept it, Terminate ended it; idle on-device chat ⌘W → past chat, Chat entry back; running chat ⌘W → "Stop the reply in …?" sheet, Cancel kept it, Stop finished it and closed the view. Quit Pre.
- **Note** — Return from `osascript keystroke` didn't press the Terminate sheet's default button; pressing it through AX worked. Not investigated (the alert itself is unchanged).
- **Needs human check** — Return/Esc on the Terminate and Stop sheets with a real keyboard.
- **Next** — See Current state.


## Step 17 · Left swipe on chat and terminal entries · 2026-11-25

- **Request** — Commit the Chat launcher (`3048b86`), then make left swipe on chats work like terminals (confirm only while running), and show Hide when swiping the Terminal and Chat entries that have no session.
- **Changes** — `SidebarSwipeActions.for` (`SidebarClose.swift`): Terminal/Chat launchers → `.confirm("Hide")`; chats → `.confirm("Stop")` while running, else close immediately (active → finish to past chat, past → remove). `swipeActions` counts a running chat as busy (`SidebarCloseUI.swift`). Help: `01-workspaces.md`, `08-chats.md`. Test `leftSwipeOnTerminalsAndChatsAsksOnlyWhileRunningAndLaunchersAskHide`.
- **Verified** — `scripts/test.sh`: 376 tests passed. Live (`swift scripts/swipe.swift 100 <row y> -120 0 12` on `/tmp/prechat`): Chat and Terminal launchers revealed **Hide** (Esc kept them); a running fixture chat revealed **Stop**; pressing it (title-only AX match) finished the chat; an idle active chat swiped straight to past chats ("hi" below the separator, Chat launcher back); swiping a past chat removed it. Quit Pre.
- **Note** — `scripts/ax-press.swift` matches title or label, so the chat view's Stop (label) wins over the sidebar's Stop (title); match the title only to press the swipe button. A finished chat's row slides out and reappears below the separator (`beginClosingRow` clears after the layout duration).
- **Needs human check** — Feel of a chat row sliding out and reappearing as a past chat; Hide on the Terminal/Chat entries.
- **Next** — See Current state.


## Step 17 · Chat launcher entry · 2026-11-25

- **Request** — Commit Step 17 part 1 (`783283f`), then add a persistent "Chat" entry like Terminal's.
- **Changes** — `SmartEntry.chatLauncher` (`id "chat"`, kind `.chat`, persistent); `ChatSessions.sidebarEntries` leads with it while no chat is active (`entries` = chats only, used when there's no main folder); `WorkspaceWindow.swift` `rawEntry`/`selectionChanged`/`open` route it to `newChat(splitting:)` and Go-menu unhide; `newChat` replaces a view showing the launcher; `MainArea.swift` placeholder with New Chat; `docs/help/08-chats.md`; test `chatLauncherShowsWhileNoChatIsActive`.
- **Verified** — `scripts/test.sh --filter "ChatSessionsTests|TerminalSessionsTests|SidebarListTests"`: 28 passed. Live on `/tmp/prechat` with a fresh build: sidebar `prechat, Chat, Terminal, Configure Task`; clicking Chat opened "New Chat" split beside `Math.swift` in the same row position with the composer focused (typing enabled Send); Finish Chat brought the Chat row back. Quit Pre.
- **Note** — An older Pre was still running from 09:13 and `open` reused it; check `ps -o lstart=` against the binary before driving.
- **Next** — See Current state.


## Step 17 part 1 · Chat entries, chat view, fixture & on-device adapters · 2026-11-25

- **Request** — "proceed" with PLAN step 17.
- **Changes**
  - EditorCore: `ChatSessions.swift` (new: `ChatProvider`, `ChatAttachment`, `ChatMessage`, `ChatDraft`, `ChatSession` with transcript reducer over `AgentEvent`, follow-up queue, active→past lifecycle; `ChatSegment` Markdown fence splitter), `ChatAdapters.swift` (new: `ChatAdapter` protocol, `FixtureChatAdapter`, `ChatPromptBuilder`, `OnDeviceChatAdapter`), `HelpContext.swift` (new: `HelpContextSelector`, `HelpPassage`), `SmartEntry.Badge` `.review`/`.failed`, `EditorCommand.newChat` (⌘K, global), `DefaultLocation` chat rule.
  - App: `ChatsUI.swift` (new: `ChatComposer`, model extension, `ChatView`, pills, code blocks with Copy, provider menu, Stop ⌘.), wiring in `WorkspaceWindow.swift`, `MainArea.swift`, `SidebarCloseUI.swift` (close = finish active / remove past), `SmartEntrySidebar.swift` (badges; Stop/Finish/Remove; New Chat with File), `FileBuffer.swift` (editor context menu), `UnifiedMatches.swift` (Ask in New Chat), `WorkspaceCommands.swift`, `CommandRouting.swift`, `IntelligenceCoordinator.swift`.
  - `docs/help/08-chats.md` (new).
- **Verified**
  - `scripts/test.sh`: 374 tests in 42 suites passed (new `ChatSessionsTests` 9, `ChatSegmentTests` 2, layout chat default 1). Help test: "How do I configure a build task for my Swift package?" → `04-terminal-and-tasks` › Define a task (with the JSON example); "Write a Swift function that reverses a linked list" → no passage.
  - Live in `build/Pre.app` on `/tmp/prechat`: File › New Chat + "How do I configure a build task?" on **On-Device Model** streamed a reply with a Guide pill (Terminal, tasks and problems › Define a task) and a copyable `json` block mirroring the bundled example; ⌘K opened a second chat; fixture chat "Fix the parser" + queued "and add tests" both ran, sidebar showed the eye review badge and Mark as Reviewed; Stop mid-reply kept partial text + "Stopped."; Finish Chat moved the row below the separator as a past chat with transcript intact; ⌘L → Math.swift then ⌘K opened the chat split beside the file with a `Math.swift` pill. Quit Pre (`pgrep -x Pre` empty).
- **Note** — The first ⌘K right after the Open panel closed didn't reach the menu (window not yet key); later ⌘K worked. Scripted editor focus via `entire contents` failed, so the selection pill is unverified live. Fixture edits are reported only (`Fixture/Example.swift`), never written. Chats aren't persisted; Undo of a chat close isn't supported.
- **Needs human check** — Chat look in light/dark, auto-scroll while streaming, selection pill from a real selection, swipe-left on chat rows.
- **Next** — See Current state.

## Stronger dark card text (branch `dark-text-contrast`) · 2026-11-25

- **Request** — Dark Mode text on cards lacks contrast; try stronger text colors (surfaces unchanged). Keep separators at the system color. Then fix the Changes card, which didn't match other cards, and check the rest.
- **Changes** — First commit `46b78c9` set a three-level `foregroundStyle` on each card. Replaced, because SwiftUI derives `.secondary`, `Divider`, `.separator` and control bezels from it: secondary text got dimmer (181 → 165), dividers 91 → 152, and button bezels and link colors changed. Now `PaneSurfaces.swift` has `NSColor.paneLabel/paneSecondaryLabel/paneTertiaryLabel` (dark white at 92/68/40%, light = system) and `Color.paneSecondary/.paneTertiary`. Card views (Settings, Keyboard, Find, Explorer, Git, Tasks, Problems, Worktrees, Help, card header) use them in place of `.foregroundStyle(.secondary/.tertiary)`; sidebar and unified input are unchanged. AppKit: gutter numbers, history arrows, default comment color, theme `secondaryLabel`. Card consistency: Changes `List` and explorer list mode use `.scrollContentBackground(.hidden)`; commit message and Settings text fields use the new `paneTextField()` (plain field on `paneInputSurface`) instead of `.roundedBorder`.
- **Verified** — `scripts/build-app.sh`; opened `pre` and measured cropped captures (dark). Card background 68 in Changes, Worktrees, Explorer, Settings and Find. Terminal and task output keep their darker `textBackgroundColor` by design (human). Changes row bezels 86 (were 155). Settings descriptions 181 → 203, titles 230 (same as `main`). Home links blue. Quit Pre (`pgrep -x Pre` empty).
- **Needs human check** — Code editor comments and line numbers, Problems, Help, Tasks editor; Settings text fields' look; light mode.
- **Note** — Never set a multi-level `foregroundStyle` on a container to recolor text; use `.paneSecondary` / `.paneTertiary` per view. Only `46b78c9` is committed; this follow-up is uncommitted on `dark-text-contrast`.

## Dark Mode surface swap tried and rejected · 2026-11-25

- **Request** — Try swapping dark card and main-area colors for more contrast; then revert to the old look.
- **Changes** — None kept. The swap (cards at under-page RGB 40, main area lifted to ≈ RGB 50, inputs at text background RGB 30) was built on a throwaway branch, reviewed, and discarded.
- **Note** — The human prefers lifted cards on the darker under-page surface. Do not retry the inversion; raise contrast another way.

## Monochrome Help topic icons · 2026-11-25

- **Request** — Match the colors of the Help topic icons to the monochrome Settings category icons.
- **Changes** — In `Sources/Pre/UserGuide.swift`, replaced the per-topic colored filled symbols with outline symbols (`GuideTopic.symbolName`). Rows now copy `SettingsView.categoryRow`: 13 pt icon in the accent color when selected and secondary otherwise, title in primary or secondary, and 8/6 padding on a continuous rounded selection. Long titles wrap instead of truncating. Help is intentionally an in-window view, not a window with a native sidebar. Removed the superseded "Integrated Help title bar" and "Help sidebar selection" log entries and corrected the Help note in `.agents/skills/native-editor/references/toolchain-and-titlebar.md` and Current state.
- **Verified** — Ran `scripts/build-app.sh`, opened Help → Pre User Guide with the `minimal` fixture, and checked a cropped capture of the topic list. The selected row has a blue outline icon and the others are gray. "Unified input and suggestions" wraps to two lines. Quit Pre and confirmed `pgrep -x Pre` was empty.
- **Needs human check** — Light appearance.
- **Next** — Begin PLAN step 17 with the chat smart entry and AFM adapter.

## AFM help topic · 2026-11-25

- **Request** — Give all shipped AFM features a separate section in the manual.
- **Changes** — Added `docs/help/07-on-device-intelligence.md` covering model controls, intent previews, setting changes, search proposals, result ordering and sidebar ranking. The unified input topic points readers there.
- **Verified** — Ran `scripts/build-app.sh`, `diff -r docs/help build/Pre.app/Contents/Resources/Help`, and `codesign --verify --strict build/Pre.app`. Opened Help → Pre User Guide, selected the AFM topic, and read its four section headings through Accessibility. Quit Pre and verified `pgrep -x Pre` was empty.
- **Next** — Begin PLAN step 17 with the chat entry and AFM adapter. Extend the AFM topic once chat works in the app.

## Markdown user guide · 2026-11-25

- **Request** — Ship concise Markdown help for existing features, keep it current, and plan for agents to consult it.
- **Changes** — Added six topics in `docs/help/`. The build copies the Markdown to `Contents/Resources/Help` before signing. Help → Pre User Guide opens a selectable, offline reference (`UserGuide.swift`), since reworked into an in-window view. Added the documentation rule to AGENTS.md and selective CLI/AFM help context to PLAN step 17.
- **Verified** — Ran `scripts/build-app.sh`, `diff -r docs/help build/Pre.app/Contents/Resources/Help`, and `codesign --verify --strict build/Pre.app`. Opened the guide through the Help menu in the signed app, selected each of six topics via Accessibility, and read each article and the Swift task JSON from the window. Parsed the fenced JSON examples. Quit Pre and verified `pgrep -x Pre` was empty.
- **Note** — Topics use a level-one title, section headings, short paragraphs and occasional fenced examples. The source files are also readable directly by tools.
- **Next** — Begin PLAN step 17 at the chat entry and AFM adapter. Verify a task setup question receives the bundled task reference and an unrelated coding question receives no guide text.
