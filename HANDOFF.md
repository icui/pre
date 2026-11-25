# Implementation handoff

## Current state

About 3 KB: what the next agent needs today. Durable findings go in `.agents/skills`, decided design in DESIGN.md, history in the log and `docs/archive/HANDOFF.md`.

- **Done** — Steps 1–16 complete; Step 17 (Chats & AFM adapter) **part 1 done** (committed through `f1f325a`): chat entries, chat view, fixture + on-device adapters, Help passages. Part 2a **chat profiles done** (`8335bee`). Part 2b **Find/Problems attachments** and 2c **intent-preview chat target** done (uncommitted). Remaining 17: plan drafting/saving, chat persistence. Then `18` Claude Code → `19` Codex → `19b` Antigravity → `20` Orchestration. Repo `icui/pre` (`origin`, SSH).
- **AFM3 (Step 16)** — `InterfaceIntelligence.swift`, `AFM3Intelligence.swift` (curated / AFM3 / fixture providers). Surfaces: sidebar smart boost (deferred while `heldSidebarOrder != nil`), unified-input Intent Preview (Tab or 180 ms auto-trigger `intelligence.intentAutoTrigger`, confirm before acting), Find in Files proposals + bounded reordering. Details in the interface-intelligence skill.
- **Terminal, Tasks & Worktrees (13–15)** — Vendored SwiftTerm (`Vendor/SwiftTerm`); terminals ⌘J/⌃`; tasks `.pre/tasks.json` + global, Problems ⇧⌘M; Worktrees entry (`WorkspaceRegistry` one window per main folder).
- **Help** — In-window `UserGuide` entry from bundled `docs/help/` (copied to `Help/`); update the matching topic with user-facing changes. Chats get passages via `HelpContextSelector`.
- **Chats (Step 17 part 1)** — `ChatSessions.swift` (`ChatSession`/`ChatSessions`, badge mapping, queue, `ChatSegment` fences), `ChatAdapters.swift` (`ChatAdapter`, `FixtureChatAdapter`, `OnDeviceChatAdapter` streaming snapshots→deltas, `ChatPromptBuilder` bounded to `contextSize` − 1024 reply tokens, ¼ reserved for history), `HelpContext.swift` (`HelpContextSelector`: needs a title/heading word hit and score ≥ 4). App: `ChatsUI.swift`; sidebar **Chat** launcher (shown while no chat is active, like Terminal), File › New Chat ⌘K (global scope; terminal ⌘K stays Clear Screen); chats open split right of a focused file (`DefaultLocation`). Profiles (`ChatProfiles.swift`): built-in Ask/Plan/Fixture + `agent.chatProfiles` (objectList, workspace scope; same name replaces a built-in), default `agent.chatProfile`; composer menu switches profile (same provider only after the first message); Plan profile instructions ask for `Goal:` / `Steps:` `1. … — Done when: …` / `Blockers:`, which plan saving should parse. Chats live in memory only. × / ⌘W ends or resets what a view shows (`ViewCloseAction`; asks only for running or unsaved work); − minimizes; popups only dismiss.
- **Next** — Continue PLAN step 17 part 2: plan drafting (save goal/priorities/blockers with the chat, persisted under `.pre/`, readable without the transcript). Works when a reopened project shows the saved next step and it can be delegated from a chat.
- **Temporary items** — `docs/TEMPORARY.md` lists prototype menus, the Fixture chat profile (kept for now, human 2026-11-25), debug/test defaults and migration code; AGENTS.md requires adding new ones there.
- **Policies & Toolchain** — Never run automated prompts through `claude`/`codex` CLIs (on-device AFM3 is fine). Keep builds in `build/Pre.app`; quit Pre before `open build/Pre.app` and at task end. Numbers before pictures, cropped captures, max 3 visual rounds. Sidebar icons gray; color = state; springs bounce 0; unified 3-level `PaneSurfaces.swift`; bundle ID `dev.ccui.pre`, `"Pre Local Signing"`, target macOS 26; macOS 27.2.1, CLT, Swift 6.4.2, SDK 27.2 (no `@State`, `@Entry`, `#Preview`, SwiftPM plugins, or Metal).

**Needs human check (carried forward; details in log)**
- Step 17 profiles: Settings › Agents › Chat Profiles Add Profile / Customize / edit fields / remove (writes `agent.chatProfiles`); a custom profile's instructions changing an on-device reply.
- Step 17 part 1: chat view light/dark look, streaming scroll feel, New Chat with Selection pill (`Math.swift:1–3`) from a real editor selection, swipe-left on chat rows.
- Step 16 (AFM3): light/dark polish of Intent Preview, Settings `PreSettingProposalBanner`, Find `PreFindProposalBanner` & `Relevance` toggle/reasons; sidebar hover deferral feel.
- Steps 10–15: light/dark unified pane surfaces & lighter inputs, Worktrees/Merge/Cherry-Pick, swipe/hover feel, slim terminal scroller, IME/dead keys, real remotes, disk sync with agents/Git.

## Log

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

## Step 16 polish · Unified input Tab intent trigger, configurable auto-trigger & AFM3 prewarm · 2026-11-25

- **Request** — Add a faster way to trigger unified-input intent guessing via `Tab`, keep auto-trigger on by default but make it configurable in Settings, and speed up on-device AFM3 intent inference.
- **Changes**
  - `Sources/EditorCore/SettingsSchema.swift`, `Sources/Pre/SettingsView.swift`: added global `intelligence.intentAutoTrigger` (`Bool`, default `true`, `.proposeChange`, titled `Auto-Predict Intent While Typing`) under `General › On-Device Intelligence`.
  - `Sources/EditorCore/InterfaceIntelligence.swift`, `Sources/EditorCore/AFM3Intelligence.swift`: added `prewarmIntentClassifier(for:)` on `InterfaceIntelligenceProvider` with a single-shot `IntentSessionWarmPool` (`LanguageModelSession.prewarm(promptPrefix:)` warmed on unified-input focus), compacted `classifyIntent` to a 5-field schema (`kind`, `targetID`, `payload`, `includeGlob`, `settingScope`) relying on `IntentPreviewValidator`'s deterministic reasons, and tightened `findInFiles` NL-echo/non-wildcard-glob validation.
  - `Sources/Pre/CommandResultsPopover.swift`, `Sources/Pre/UnifiedInputBox.swift`: added `Tab` (`insertTab:`) handling before `results.isShown` so `Tab` (1) skips the 180 ms debounce or attaches to an already in-flight classification for the same query without restarting, (2) displays an immediate `PreIntentLoadingRow` (`Interpreting intent…`) spinner row and auto-selects `PreIntentPreviewRow` upon arrival, (3) jumps straight to `PreIntentPreviewRow` when already visible, and (4) falls through to standard macOS focus navigation when empty/ineligible/unavailable (leaving `Shift+Tab` untouched). Added a discoverability hint when `intelligence.intentAutoTrigger == false` and no deterministic match exists.
  - `Sources/Pre/FindInFilesView.swift`: added `prewarmSearchProposal` on view appear and `focusRequest` (backing `proposeSearch` with its own one-shot warm pool and stable workspace-first prompt prefix), and gated automatic natural-language search proposals behind `intelligence.intentAutoTrigger` while keeping the manual ✨ `Propose` button always active.
  - `Tests/EditorCoreTests/InterfaceIntelligenceTests.swift`, `.agents/skills/interface-intelligence/SKILL.md`: added `intentAutoTriggerSettingSchema` test, updated live AFM3 benchmark to prewarm both `classifyIntent` and `proposeSearch`, and recorded prewarm/compact-schema measurements.
- **Verified**
  - `scripts/test.sh --no-parallel`: **361 tests in 40 suites passed**.
  - `PRE_LIVE_AFM3=1 scripts/test.sh --no-parallel --filter liveAFM3ScenarioBenchmark`: **10/10** scenarios accurate, `warm=true`, latency **`1225–1505 ms`** (down from `1640–2007 ms`).
  - `scripts/build-app.sh` + live AX in `build/Pre.app`:
    - `intelligence.intentAutoTrigger = false`: `"make font size 15"` showed `Press Tab to interpret with on-device intelligence.`, `Tab` immediately showed `AXBusyIndicator` + `Interpreting intent…`, then auto-selected `Set Font Size to 15` (`*SEL*`), and `Return` confirmed and dismissed the popover.
    - `intelligence.intentAutoTrigger = true`: `"settings"` kept deterministic row 1 selected after auto-trigger, and `Tab` jumped selection straight to row 5 (`Suggested action: Settings…`).
    - Quit Pre (`pgrep -x Pre` empty).
- **Needs human check** — Feel of `Tab` + `Interpreting intent…` spinner row in light/dark mode and the new `Auto-Predict Intent While Typing` toggle in Settings.
- **Note** — Uncommitted per standing rule.
- **Next** — Begin PLAN step 17 (Chat smart entries and AFM adapter) from Current state.

## Step 16 · Interface intelligence (AFM3) & roadmap update · 2026-11-25

- **Request** — Commit the lighter shared pane input box (`0b8291d`), proceed with PLAN step 16 (Interface intelligence / AFM3), add an on-device AFM adapter to Step 17, and add an Antigravity adapter after Codex (Step 19b).
- **Commit** — Committed lighter shared pane inputs at `0b8291d` (`Lighten shared pane input field background`).
- **Decisions**
  - **Zero-macro guided generation**: Used `DynamicGenerationSchema` + `GenerationSchema(root:dependencies:)` + `GeneratedContent` (macOS 26.0+) instead of `@Generable` macros, avoiding CLT SwiftPM macro plugin issues. Pass `dependencies: []` whenever child schemas are embedded inline (`GenerationSchema` rejects duplicating inline schemas in `dependencies:`).
  - **Prompt & validation safety**: Place `User input` at the end of `classifyIntent` prompts, cap candidate lists by `contextSize` (8192 vs 4096), map sidebar/search IDs to compact `"1"…"N"` slot enums, and validate every target against real commands, configured tasks, workspace files, and `SettingsRegistry` (`agentPolicy == .proposeChange` only; `.readOnly` settings always rejected).
  - **`find.openResultIn` revisit**: Kept result-click placement 100% deterministic (`automatic`: main area from Find popup, popup from docked Find view) per `DESIGN.md` ("Same action, same result" / "Clicks, drags and swipes never involve the model").
- **Changes**
  - `PLAN.md`: updated Step 17 to `17. Chat smart entries and AFM adapter`, added Step `19b. Antigravity adapter` after `19. Codex adapter`, and updated execution layer/order notes.
  - `Sources/EditorCore/InterfaceIntelligence.swift` (new), `AFM3Intelligence.swift` (new), `SmartEntry.swift`, `DynamicSidebarOrder.swift`: protocol `InterfaceIntelligenceProvider`, `CuratedSidebarRanker`, `CuratedInterfaceIntelligence`, `FixtureInterfaceIntelligence`, `AFM3InterfaceIntelligence` (actor-isolated greedy `IntelligenceDecisionCache`, live `SystemLanguageModel.default.availability` re-check, `#available(macOS 27, *)` variant display name), `IntentPreviewValidator`, `SearchProposalValidator`, `WorkspaceSearchEngine.looksLikeNaturalLanguageQuery`, and `DynamicSidebarOrder.sorted(..., preferredOrder:)` preserving `heldOrder` and past-terminal closing order.
  - `Sources/Pre/IntelligenceCoordinator.swift` (new), `SidebarCloseUI.swift`, `SmartEntrySidebar.swift`, `WorkspaceWindow.swift`: wired curated ranking + background AFM3 smart boost deferred while `heldSidebarOrder != nil`, non-persistent ranking reasons in tooltips/AX, and instant clearing when `intelligence.enabled` turns off.
  - `Sources/Pre/CommandResultsPopover.swift`, `UnifiedInputBox.swift`, `SettingsView.swift`: added Intent Preview section (`Suggested Action · Confirm to run`) below top deterministic matches without hijacking selection, `PreNoMatchNoteRow` when off/unavailable with 0 matches, live `PreIntelligenceStatusLabel` in Settings, and inline `PreSettingProposalBanner` (`Apply`/`Cancel`) inside Settings for `.settingChange` intents.
  - `Sources/Pre/FindInFilesView.swift`: added automatic natural-language search proposals + `PreFindProposeButton`, editable/runnable `PreFindProposalBanner` (`Edit` / `Use Search` / dismiss), bounded post-search `reorderSearchResults` with one-line reasons, `PreFindOrderToggle` (`Relevance` -> path order), and user-action guard so results never reorder after clicking a match.
  - `Tests/EditorCoreTests/InterfaceIntelligenceTests.swift` (new): 9 deterministic unit tests + opt-in `PRE_LIVE_AFM3=1` `liveAFM3ScenarioBenchmark`.
  - `.agents/skills/interface-intelligence/SKILL.md`: recorded `DynamicGenerationSchema` findings, prompt layout rules, and live AFM3 latency + scenario results.
- **Verified**
  - `scripts/test.sh --no-parallel`: **360 tests in 40 suites passed** (including all 9 deterministic `InterfaceIntelligenceTests`).
  - `PRE_LIVE_AFM3=1 scripts/test.sh --no-parallel --filter liveAFM3ScenarioBenchmark` on **AFM 3 Core Advanced (8192 tokens)**: sidebar boost `1314 ms` cold / `18 ms` cached; **10/10** Intent Preview scenarios accurate (`1640–2007 ms`, including rejecting `readOnly` `agents.claudePath` and ambiguous `"hello there"`); Find search proposals `1439–1773 ms` (`tasks\.json` in `Sources/**`, `swipeClose|SidebarHandler` in `Sources/**/*.swift`); Find result reordering `1628 ms` (promoted `Sources/EditorCore/Tasks.swift` first).
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app` (isolated `-PreSettingsPath /tmp/pre-step16-settings.json`):
    - **Model ON**: Settings `PreIntelligenceStatusLabel` reported `AFM 3 Core Advanced · Available (8192 tokens)`; unified input `"make font size 15"` showed `Suggested Action` (`Set Font Size to 15`) without hijacking deterministic row 0, and clicking it opened Settings to `Workspace › Editor › Font Size` with `PreSettingProposalBanner` (`13 → 15`, `Apply`/`Cancel`, captured `build/screenshots/step16_setting_proposal.png`); Find in Files `"where do we parse tasks.json"` auto-proposed `tasks\.json` in `Sources/**` (`PreFindProposalBanner`), `Use Search` streamed 58 matches in 13 files and reordered `Tasks.swift` to top with one-line reasons + `PreFindOrderToggle` (`Relevance`, captured `build/screenshots/step16_find_relevance.png`), and clicking `PreFindOrderToggle` restored path order; sidebar AX confirmed curated/boosted reasons on non-persistent rows.
    - **Model OFF (`intelligence.enabled = false`)**: Settings reported `Turned off in Settings`; Find in Files omitted `PreFindProposeButton`, `PreFindProposalBanner`, and `PreFindOrderToggle` while running plain search; Home window unified input with zero matches showed `No matching commands or files. On-device intelligence is off; use $ for Terminal or / for commands.`. Quit Pre (`pgrep -x Pre` empty).
  - Follow-up layout polish (2026-11-25): added Steps 25 (`Semantic & tool-assisted code search`) and 26 (`Local usage learning`) to `PLAN.md`; replaced multi-line attributed labels in `CommandResultsPopover.swift` with `TwoLinePopoverCellView` (separate single-line truncated title/detail labels + `backgroundStyle` selection tinting, `48 pt` intent row) to stop vertical clipping; restructured `FindInFilesView.proposalBanner` with a 3-row layout and `ProposalChipFlow` single-line rounded chips so narrow splits wrap cleanly instead of squeezing chips into tall ovals. Rebuilt `build/Pre.app` and verified both crops (`step16_intent_fixed_v2.png`, `step16_proposal_fixed_v2.png`).
- **Needs human check** — Light and dark mode appearance of the Intent Preview row, Settings `PreSettingProposalBanner`, Find in Files `PreFindProposalBanner`, and `Relevance` pill/reason subtitles; real-world feel of sidebar boost timing and hover deferral.
- **Next** — Begin PLAN step 17 (Chat smart entries and AFM adapter) using `agent-sessions`, `interface-intelligence`, and `native-editor` skills: add chat smart entries, main-area chat UI with streaming/context pills/copyable code blocks/cancel, and an on-device AFM3 chat adapter behind the agent adapter protocol.

## Softer shared pane input boxes · 2026-11-25

- **Request** — Commit the unified pane surface styling (`a4e218d`), then make the input box fill a bit lighter.
- **Changes**
  - `Sources/Pre/PaneSurfaces.swift`: added `NSColor.paneInputBackground` (`NSColor.underPageBackgroundColor` in Dark Mode, `RGB 53,53,53` vs `40,40,40` for raw `.textBackgroundColor`, staying recessed beneath `69,69,69` pane canvas and `76,76,76` cards; keeps `.textBackgroundColor` in Light Mode) and promoted `WorktreeInputField` into shared `PaneInputField` (backed by `OccludableTextField` + `paneInputSurface`).
  - `Sources/Pre/WorktreesView.swift` & `Sources/Pre/TasksEditorView.swift`: switched both views' single-line form fields to `PaneInputField` (keeping monospaced font and existing accessibility identifiers); `SettingsView.searchField` inherits `paneInputBackground` via `paneInputSurface`.
- **Verified**
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app` on `/Users/ccui/Documents/pre` (`build/screenshots/four-views-lighter-inputs-v3.png`): confirmed pixel-identical `(53,53,53)` input fill across `Configure Task` (`Label`), `Worktrees` (`Location`), and `Settings` (`Filter settings…`) against `(69,69,69)` canvas and `(76,76,76)` cards/wells, and verified typing `demo` stayed focused in `PreWorktreeBranchField` (`PreWorktreePathField=/Users/ccui/Documents/pre-demo`). Quit Pre (`pgrep -x Pre` empty).
- **Needs human check** — Lighter input box shade in dark mode and light mode across `Configure Task`, `Worktrees`, and `Settings`.
- **Note** — Uncommitted per standing rule.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) from Current state.

## Step 15 commit & unified pane surface design · 2026-11-25

- **Request** — Commit Step 15 first, then create a consistent, intuitive, readable visual design across `Configure Task`, `Build Pre`, `Worktrees` (preferring card-style form over full-width band), and `Settings`, including adding a hairline border to `Build Pre`'s command well.
- **Commit** — Committed Step 15 (Worktrees + focus/non-blocking deletion fixes) at `0e032a9` (`Step 15: Add Git worktrees entry, creation, window isolation, and removal`).
- **Design Pattern** (`Sources/Pre/PaneSurfaces.swift`) — Unified all four utility/form panes around three clear depth levels on `NSColor.entryCardBackground`:
  1. **Pane canvas**: `entryCardBackground` directly for scroll areas, toolbars, and footers, separated by hairline `Divider()`s (eliminating `.bar` strips in `TasksEditorView` and opaque dark `Form` / sidebar backdrops in `SettingsView`).
  2. **Contained card / read-only well** (`.paneCardSurface`): `.fill.quaternary` lift + `0.5 pt` `.separator.opacity(0.7)` hairline border — used for `Build Pre`'s `COMMAND` and `Environment` wells, `Worktrees`'s `CreateWorktreeForm` card and `linkedWorktreeBanner`, `TasksEditorView` variable chips, and matching `SettingsView`'s grouped `Form` section cards once `.scrollContentBackground(.hidden)` reveals `entryCardBackground`.
  3. **Editable text input** (`.paneInputSurface`): recessed `NSColor.textBackgroundColor` + `0.5 pt` `.separator.opacity(0.8)` hairline border (`1.5 pt` `.tint` when focused) — matching macOS `.textFieldStyle(.roundedBorder)` across `Configure Task`, `Worktrees`, and `Settings`.
- **Changes**
  - `Sources/Pre/PaneSurfaces.swift` (new): shared `paneCardSurface(cornerRadius:)` and `paneInputSurface(isFocused:cornerRadius:)` view modifiers.
  - `Sources/Pre/TaskViews.swift`: applied `.paneCardSurface` to `ConfiguredTaskReadyView`'s command (`8 pt`) and environment (`6 pt`) wells so they keep their calm contrast with crisp hairline borders.
  - `Sources/Pre/WorktreesView.swift`: restored card-style `CreateWorktreeForm` (`10 pt`) and `linkedWorktreeBanner` (`8 pt`) via `.paneCardSurface`, switched `WorktreeInputField` to `.paneInputSurface(isFocused:)` for high-contrast recessed editing, and unified `WorktreeRow` hover/pill fills to `.fill.quaternary`.
  - `Sources/Pre/TasksEditorView.swift`: removed mismatched `.background(.bar)` from top/bottom bars, aligned wide-mode selected task rows with `SettingsView`/`FindMatchRow` (`Color.accentColor.opacity(0.14)` + accent icon), and styled variable chips with `.paneCardSurface(cornerRadius: 5)`.
  - `Sources/Pre/SettingsView.swift`: added `.scrollContentBackground(.hidden)` to both grouped `Form` views, removed the darker sidebar column tint so wide and compact layouts share `entryCardBackground`, used `.paneInputSurface` on `searchField`, and replaced the blue compact `.pickerStyle(.segmented)` category bar with `CardHeaderCapsule` + `ToolbarTextSegment`.
- **Verified**
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app` on `/Users/ccui/Documents/pre`: opened all four views (`Configure Task`, `Build Pre`, `Worktrees` with `New Worktree` open, `Settings`) in a 2×2 grid, captured `build/screenshots/four-views-unified.png`, and confirmed all four panes now share the same canvas, elevated card/well border grammar, recessed editable inputs, and neutral capsule switchers; verified typing `demo` stayed focused in `PreWorktreeBranchField` (`focused=1`, `PreWorktreePathField=/Users/ccui/Documents/pre-demo`). Quit Pre and verified `pgrep -x Pre` empty.
- **Needs human check** — Visual check of all four views in **light mode**, wide-mode `Settings`/`Configure Task` splits, and dark-mode contrast/feel.
- **Note** — The unified surface changes (`PaneSurfaces.swift`, `TaskViews.swift`, `WorktreesView.swift`, `TasksEditorView.swift`, `SettingsView.swift`, `HANDOFF.md`) are uncommitted per standing rule.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) from Current state.

## Step 15 follow-up · Worktree form focus/styling & non-blocking deletion · 2026-11-24

- **Request** — Fix two issues in Worktrees: (1) the input boxes in Create Worktree had inconsistent colors and weren't treated as focused (typing triggered Just Type), and (2) deleting a worktree made the UI feel stuck briefly.
- **Causes**
  - `.forwardReadOnlyTyping()` was attached to `WorktreesView`'s parent `ScrollView`, and `forwardReadOnlyTyping()` (`UnifiedInputBox.swift`) intercepted `.onKeyPress` without checking if an editable `NSTextView` / `NSTextField` was first responder, stealing every typed character to the unified input box. `CreateWorktreeForm` also used `.textFieldStyle(.roundedBorder)` inside a custom card fill instead of matching `UnifiedInputBox` / `FindInFilesView`'s `.fill(.fill.quaternary)` + `.separator`/`.tint` border styling.
  - On worktree deletion, `removeWorktree` ran a full `git status --porcelain=v2 -z -uall` before showing any progress state; `WorkspaceWindow.onDisappear` didn't stop `FolderWatcher` (`FSEventStreamStop` also ran synchronously on `@MainActor`), so deleting a worktree's files could flood `@MainActor` with `diskChanged` events; `runGitAction` + `refreshRelatedRepoWindows` triggered back-to-back debounced `refreshGit()` passes with sequential per-worktree `git status -uall` calls; and `WorkspaceRegistry.window(for:)` / `WorktreeRow` ran `resolvingSymlinksInPath()` and `FileManager.fileExists` during SwiftUI renders.
- **Changes**
  - `Sources/Pre/UnifiedInputBox.swift`: `forwardReadOnlyTyping()` now returns `.ignored` when `window.firstResponder` is an editable `NSTextView` or `NSTextField`.
  - `Sources/Pre/FindInFilesView.swift`: added `onFocusChange` (`becomeFirstResponder` / `textDidEndEditing`) to `OccludableTextField`.
  - `Sources/Pre/WorktreesView.swift`: removed `.forwardReadOnlyTyping()` from the `ScrollView`; replaced `CreateWorktreeForm`'s fields with `WorktreeInputField` (`.fill(.fill.quaternary)` + `.separator` / `.tint` focus border matching `UnifiedInputBox` and `FindInFilesView`, auto-focus on open, Return submits, Esc cancels, Tab moves to Location); added `removingPaths` inline spinner & disabled state; avoided upfront `git status` on click (`git worktree remove` refuses dirty worktrees without touching disk, and cached change counts / open-window unsaved+busy checks still prompt immediately); stopped the closing worktree window's watcher before closing; optimistically removed the row on `git worktree remove` success with a single immediate `refreshRelatedRepoWindows`; removed `FileManager.fileExists` from `WorktreeRow.body`.
  - `Sources/EditorCore/DiskChanges.swift`: `FolderWatcher.stop()` sets a lock-protected stopped flag immediately (dropping in-flight events) and tears down `FSEventStream` asynchronously on its serial queue.
  - `Sources/Pre/WorkspaceWindow.swift`, `WorkspaceRegistry.swift`, `GitWorkspace.swift`: added `stopWatcher()` (called in `.onDisappear`), cached resolved folder paths in `WorkspaceRegistry` (`isOpenResolvedPath`), added `refreshStatus` on `runGitAction` and `immediate` on `refreshGit`, and parallelized per-worktree status probes with `withTaskGroup`.
- **Verified**
  - `scripts/test.sh --no-parallel`: **350 tests in 39 suites passed**.
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app`: `Workspace › New Worktree…` auto-focused `PreWorktreeBranchField`; real `CGEvent` typing (`demo`) stayed in `PreWorktreeBranchField` (`path=/tmp/pre-wt-debug/repo-demo`, no Just Type); Esc dismissed the form; captured `build/screenshots/worktree-form-fixed.png` confirming `.fill.quaternary` fields match `UnifiedInputBox`; deleting an open 400-file worktree returned `AXPress` in 9.2 ms and removed the row in 68.1 ms (max AX poll latency 58.6 ms); dirty worktree removal still showed the warning sheet (`AXDefaultButton=Cancel`) and deleted on `"Remove Anyway"`. Quit Pre (`pgrep -x Pre` empty).
- **Needs human check** — `CreateWorktreeForm` input box and focus-ring contrast in light and dark mode, and perceived responsiveness when deleting a large real-world worktree.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) from Current state.

## Step 15 · Worktrees · 2026-11-24

- **Request** — Proceed on the plan (PLAN step 15: Worktrees).
- **Decisions**
  - **Path convention**: New linked worktrees default to a sibling folder `<parent>/<repo>-<sanitized-branch>` (with `-2`, `-3`, … collision suffix) and remain user-editable via text field or `NSOpenPanel` (`Choose…`).
  - **What is copied into a new worktree**: Creating a worktree checks the source checkout's `.pre/` and offers opt-in checkboxes (default on when present) to copy only personal configuration files: `settings.json` and `tasks.json`. Window-specific state (`main-area.json`, `references.json`, `terminal-history.json`) is intentionally never copied, existing destination files are never overwritten, and `.pre/.gitignore` is prepared so `.pre/` stays out of Git when `git.keepDotPreOutOfGit` is enabled.
  - **How work comes back**: Worktrees commit on their own branch in their own isolated window (`Changes`, `Tasks`, `Terminal`, buffers); work returns to the main checkout through `Changes` branch tools — `Merge Branch` (`git merge --no-edit <branch>`), `Cherry-Pick Branch Tip`, and `Cherry-Pick Commit…` (`git cherry-pick <ref>`), with `CHERRY_PICK_HEAD` conflict detection/Abort/Continue — plus Unified Input (`Merge <branch> into <current>`) and the worktree row context menu.
  - **One window per main folder**: `WorkspaceRegistry.window(for:)` compares symlink-resolved canonical paths so Git's `/private/tmp/…` matches `/tmp/…`, focusing existing worktree/main windows without duplicates. Removing a worktree closes its open window first; dirty removals prompt with `NSAlert` (`Cancel` as default Return button, `"Remove Anyway"` runs `--force`).
  - **Step 20 isolated-agent hook**: `IsolatedWorktreeRequest` (deterministic branch `pre/agent/<slug>`, sibling directory `<parent>/<repo>-worktrees/<slug>`, `--lock --reason "Pre agent run <slug>"`) and `WorktreeProvisioning` protocol implemented on `WorkspaceWindowModel` (`provisionIsolatedWorktree` / `removeIsolatedWorktree`).
- **Changes**
  - `Sources/EditorCore/GitWorktree.swift`: `GitWorktree` model, `git worktree list --porcelain -z` / newline parsers, `defaultPath`, `add`/`remove`/`lock`/`unlock`/`prune` argument builders, dirty/locked error detectors, `GitWorktreeDotPreCopy`, `IsolatedWorktreeRequest`, and `WorktreeProvisioning`.
  - `Sources/EditorCore/GitBranch.swift`, `GitRemote.swift`, `GitCommit.swift`: `mergeArguments`, `cherryPickArguments`, `GitOperation.cherryPick` (`CHERRY_PICK_HEAD` 4th probe path, compatible with 3-path callers), and cherry-pick commit blocker.
  - `Sources/EditorCore/SmartEntry.swift`, `DynamicSidebarOrder.swift`, `Keybindings.swift`, `CommandRegistry.swift`: `.worktrees` persistent entry (`persistent.worktrees`, count badge when >1), `.changes` sidebar group & scope, `newWorktree` and `openMainCheckout` commands, `GitCommandContext.isLinkedWorktree`.
  - `Sources/Pre/WorktreesView.swift`: `WorktreeCreationState`, `WorkspaceWindowModel` worktree CRUD/open/refresh/Step 20 hooks, `WorktreesView` (header, linked-worktree banner, inline `CreateWorktreeForm`, `WorktreeRow` with monochrome icons/pills/context menu).
  - `Sources/Pre/GitWorkspace.swift`, `WorkspaceRegistry.swift`, `SmartEntrySidebar.swift`, `MainArea.swift`, `WorkspaceWindow.swift`, `CommandRouting.swift`, `UnifiedMatches.swift`: worktree polling & per-worktree change counts, Merge/Cherry-Pick menus and `Open Main Checkout` back-link in `Changes`, symlink-resolved window lookup, `square.stack.3d.up` icon & `"N worktrees"` badge accessibility text, `Workspace` menu items, and Unified Input matches.
  - `Tests/EditorCoreTests/GitWorktreeTests.swift`: 8 unit and live real-`git` E2E tests covering parsing, path collision numbering, selective `.pre/` copy, Step 20 requests, merge/cherry-pick/command availability, and full worktree lifecycle.
  - `.agents/skills/source-control/SKILL.md`: added durable Worktrees & `CHERRY_PICK_HEAD` notes.
- **Verified**
  - `scripts/test.sh --no-parallel`: **350 tests in 39 suites passed** (up from 342).
  - `scripts/build-app.sh`: assembled and signed `build/Pre.app` (`"Pre Local Signing"`).
  - Live in `build/Pre.app`:
    - Non-repo folder `/tmp/pre-wt-nonrepo`: `Go` menu showed `pre-wt-nonrepo`, `Terminal`, `Configure Task` — no `Worktrees` or `Changes`.
    - Scratch Git repo `/tmp/pre-wt-scratch/mainrepo` (with `.pre/settings.json` and `.pre/tasks.json` defining `Echo OK`): `Go` showed `Worktrees` (`Worktrees, 2 worktrees` in AX); `Workspace › New Worktree…` opened inline form, auto-filled `/tmp/pre-wt-scratch/mainrepo-feature-demo` for `feature/demo`, created worktree, copied `.pre/settings.json` + `.pre/tasks.json` (leaving `git status` clean via `.pre/.gitignore`), and opened `mainrepo-feature-demo` in its own window with `Echo OK` in `Go` and `Open Main Checkout` enabled.
    - Created `worktree-note.txt` in `mainrepo-feature-demo`, verified it appeared only in the worktree's `Changes`, staged and committed (`4701267 Add worktree note`) through `Changes`, clicked `Open Main Checkout` (`PreChangesOpenMainCheckoutButton`) and verified `mainrepo` came to front with no duplicate window.
    - Merged `feature/demo` into `main` from `mainrepo`'s `Changes` branch menu (`Merge “feature/demo” into “main”`), confirming `worktree-note.txt` and `4701267` appeared in `mainrepo`.
    - Removed clean `mainrepo-feature-demo` via `WorktreesView` (closed its window and removed cleanly with no prompt); created dirty `feature/dirty` (`dirty.txt`), clicked Remove, confirmed warning sheet appeared with `Cancel` as default button (`AXDefaultButton=Cancel`, kept worktree on Cancel), and `"Remove Anyway"` deleted it from disk and `git worktree list`.
    - Caught & fixed a `FlatToolbarButtonStyle()` 32pt width truncation on `+ New Worktree` / `Prune` (switched to `.bordered` `.controlSize(.small)`) and `"N changes"` accessibility text on `.worktrees` badge; re-captured `build/screenshots/worktrees-view-fixed.png` and verified clean layout (`114x20` button, `Worktrees, 2 worktrees`).
    - Quit Pre (`osascript`), verified `pgrep -x Pre` empty, removed `/tmp/pre-wt-*`.
- **Needs human check** — `WorktreesView`, inline `CreateWorktreeForm`, and `Changes` linked-worktree banner & Merge/Cherry-Pick menus in light/dark mode and narrow splits; keyboard/VoiceOver navigation during worktree creation and removal.
- **Note** — `FlatToolbarButtonStyle` enforces a 32pt width for icon-only toolbar buttons; text-labeled toolbar buttons should use `.buttonStyle(.bordered)` `.controlSize(.small)`. Older log entries (`Step 13 part 3` and earlier) archived to `docs/archive/HANDOFF.md`. Changes remain uncommitted per standing rule.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) using the `interface-intelligence` and `native-editor` skills: define the interface-intelligence protocol, deterministic curated ranking, AFM3 (`FoundationModels`) implementation, and fixture model in `EditorCore`, then wire sidebar smart boost, unified input intent preview (with mandatory confirmation), and Find in Files natural-language search proposals & result reordering. Verify with `scripts/test.sh --no-parallel` and live in `build/Pre.app` with the model on and off.

## Past terminals ordered by closing time · 2026-11-24

- **Request** — The past-terminal sidebar row didn't update to the terminal just closed; then: sort past terminals by closing time, not access.
- **Cause** — Archives were chosen by sidebar activity; a new `terminal-history:<UUID>` has none, so an older archive the user had viewed kept the one-row slot (and the held hover order sorted the new ID last).
- **Change** — `DynamicSidebarOrder.sorted` (`Sources/EditorCore/DynamicSidebarOrder.swift`) now picks and orders `.history` rows by their input order (newest closed first, as stored); activity only places the group (or rows in Entries mode), with each archive ranking at least as recent as older ones. `transfer(from:to:)` hands the closed terminal's activity and held row to its archive (`closeTerminal`, `Sources/Pre/TerminalsUI.swift`). Tests `pastTerminalsFollowClosingOrder`, updated `sidebarLimitsApplyToDynamicRows`.
- **Verified** — `scripts/test.sh --no-parallel`: 342 tests pass. In `build/Pre.app` on `/tmp/pre-scratch`: clicked the shown archive, then ⌃⇧\` + `exit` with the pointer over the sidebar; the row switched to the newly closed `zsh`.
- **Note** — `SidebarSource` must keep passing `terminalHistory` newest first; ordering relies on it.

## Consistent pane search fields · 2026-11-24

- **Request:** the Problems filter field had less contrast than the Find in Files query row. Make them consistent and check the other views.
- **Audit:** there were three header search styles. Find used a 13 pt secondary magnifier and 13 pt text with no fill. Problems used a caption-size icon, callout text and a `.fill.quaternary` box. Settings used caption and callout sizes in a bordered text-background box. The other main-area views (tasks editor, source control) have no header search field.
- **Changes:** a new `PaneSearchField` (`Sources/Pre/PopupLayer.swift`) copies the Find row's sizes and colours and has a tertiary clear button. Problems (`TaskViews.swift`) uses it with no box. Settings (`SettingsView.swift`) uses it but keeps its bordered box, because it sits at the top of the category column rather than in a header row.
- **Verified:** in `build/Pre.app` with the `minimal` fixture, I opened Problems with ⇧⌘M and captured the header. The field now has a 13 pt icon and 13 pt placeholder with no fill, the same as Find.
- **Needs human check:** whether the bordered box in Settings should also go.

## Stable text segment widths · 2026-11-24

- **Request:** the Problems view's All / Errors / Warnings segments changed width with the selection.
- **Cause:** `ToolbarTextSegment` (`Sources/Pre/PopupLayer.swift`) set the title to medium weight when selected and regular otherwise, so the selected label was wider.
- **Changes:** the segment now sizes itself to a hidden medium-weight copy of the title and overlays the visible label. This applies to every `ToolbarTextSegment`.
- **Verified:** `swift build` and `scripts/build-app.sh` succeed. Not checked visually.
- **Needs human check:** in Problems (⇧⌘M), switching between All, Errors and Warnings should leave every segment the same width.
