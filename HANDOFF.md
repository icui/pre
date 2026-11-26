# Implementation handoff

## Current state

About 3 KB: what the next agent needs today. Durable findings go in `.agents/skills`, decided design in DESIGN.md, history in the log and `docs/archive/HANDOFF.md`.

- **Done** — Steps 1–16 complete; Step 17 (Chats & AFM adapter) **part 1 done** (committed through `f1f325a`): chat entries, chat view, fixture + on-device adapters, Help passages. Part 2a **chat profiles done** (`8335bee`). Part 2b Find/Problems attachments (`0743878`), 2c intent-preview chat target (`4186a37`), 2d project plan (`c828128`), follow-ups (`9ff3963`), 2e chat persistence (`6157346`) — **step 17 complete**. Then `18` Claude Code → `19` Codex → `19b` Antigravity → `20` Orchestration. Repo `icui/pre` (`origin`, SSH).
- **AFM3 (Step 16)** — `InterfaceIntelligence.swift`, `AFM3Intelligence.swift` (curated / AFM3 / fixture providers). Surfaces: sidebar smart boost (deferred while `heldSidebarOrder != nil`), unified-input Intent Preview (Tab or 180 ms auto-trigger `intelligence.intentAutoTrigger`, confirm before acting), Find in Files proposals + bounded reordering. Details in the interface-intelligence skill.
- **Terminal, Tasks & Worktrees (13–15)** — Vendored SwiftTerm (`Vendor/SwiftTerm`); terminals ⌘J/⌃`; tasks `.pre/tasks.json` + global, Problems ⇧⌘M; right-click menu in terminal and task views (`PreTerminalView.menu(for:)`); terminal/task selections suggest `.selection` chat pills; Worktrees entry (`WorkspaceRegistry` one window per main folder).
- **Projects** — Single-click opens files in all four explorer modes. Dragging still uses the split drop zones. Folders open as dynamic **Folder** entries (`.folder`, 3 visible by default via `sidebar.visibleRecentFolders`) by drag, right-click › Open, or ⌘L `path/`.
- **Help** — In-window `UserGuide` entry from bundled `docs/help/` (copied to `Help/`); update the matching topic with user-facing changes. Chats get passages via `HelpContextSelector`.
- **Chat context** — Other open panes and popups suggest context automatically. Editor selection or buffer text, Find, Problems, Plan and output views contribute snapshots. Other views contribute their titles. Click a context pill to toggle its pin (archive v2). Unpinned pills have a light fill and dashed border. A pinned excerpt and a different live selection in the same file can appear together. The × dismisses the suggestion until its source view reopens. Manual context from **+**, Add to Chat, Use Again and explicit New Chat actions starts pinned. Unpin it to keep it for the next message. Optional semantic suggestions remain in PLAN step 25.
- **Chats (Step 17 part 1)** — `ChatSessions.swift` (`ChatSession`/`ChatSessions`, badge mapping, queue, `ChatSegment` fences), `ChatAdapters.swift` (`ChatAdapter`, `FixtureChatAdapter`, `OnDeviceChatAdapter` streaming snapshots→deltas, `ChatPromptBuilder` bounded to `contextSize` − 1024 reply tokens, ¼ reserved for history), `HelpContext.swift` (`HelpContextSelector`: needs a title/heading word hit and score ≥ 4). App: `ChatsUI.swift`; sidebar **Chat** launcher (shown while no chat is active, like Terminal), File › New Chat ⌘K (global scope; terminal ⌘K stays Clear Screen); chats open split right of a focused file (`DefaultLocation`). Profiles (`ChatProfiles.swift`): built-in Ask/Plan/Fixture + `agent.chatProfiles` (objectList, workspace scope; same name replaces a built-in), default `agent.chatProfile`; composer menu switches profile (same provider only after the first message); Plan profile replies are saved by `ProjectPlan` to `.pre/plan.md` (Plan entry, `PlanUI.swift`). Chats persist per folder in `.pre/chats/<n>.json` (`ChatArchive.swift`). × / ⌘W ends or resets what a view shows (`ViewCloseAction`; asks only for running or unsaved work); − minimizes; popups only dismiss.
- **Next** — PLAN step 18 (Claude Code adapter): add a `claude` `ChatProvider` implementing `ChatAdapter` over the process runner and `ClaudeEventParser`, tested only with recorded fixtures/fixture scripts (never automated live prompts); extend `ChatArchive` (currently v2) with the CLI session ID for `--resume`. Works when `scripts/test.sh` replays a recorded Claude stream into a chat transcript and, in `build/Pre.app`, a Claude profile chat shows a missing-login button when signed out.
- **Temporary items** — `docs/TEMPORARY.md` lists prototype menus, the Fixture chat profile (kept for now, human 2026-11-25), debug/test defaults and migration code; AGENTS.md requires adding new ones there.
- **Policies & Toolchain** — Never run automated prompts through `claude`/`codex` CLIs (on-device AFM3 is fine). Keep builds in `build/Pre.app`; quit Pre before `open build/Pre.app` and at task end. Numbers before pictures, cropped captures, max 3 visual rounds. Sidebar icons gray; color = state; springs bounce 0; unified 3-level `PaneSurfaces.swift`; bundle ID `dev.ccui.pre`, `"Pre Local Signing"`, target macOS 26; macOS 27.2.1, CLT, Swift 6.4.2, SDK 27.2 (no `@State`, `@Entry`, `#Preview`, SwiftPM plugins, or Metal).

**Needs human check (carried forward; details in log)**
- Step 17 profiles: Settings › Agents › Chat Profiles Add Profile / Customize / edit fields / remove (writes `agent.chatProfiles`); a custom profile's instructions changing an on-device reply.
- Step 17 part 1: chat view light/dark look, streaming scroll feel, New Chat with Selection pill (`Math.swift:1–3`) from a real editor selection, swipe-left on chat rows.
- Step 16 (AFM3): light/dark polish of Intent Preview, Settings `PreSettingProposalBanner`, Find `PreFindProposalBanner` & `Relevance` toggle/reasons; sidebar hover deferral feel.
- Steps 10–15: light/dark unified pane surfaces & lighter inputs, Worktrees/Merge/Cherry-Pick, swipe/hover feel, slim terminal scroller, IME/dead keys, real remotes, disk sync with agents/Git.

## Log

## Folder entries · 2026-11-25

- **Request** — Add a "Folder" entry type that works like a reference folder. It opens by dragging from the explorer, right-click › Open, or commands. It is dynamic like files, with 3 visible by default.
- **Changes** — `SmartEntry.folder(_:relativeTo:)` and `Kind.showsExplorer` in `Sources/EditorCore/SmartEntry.swift` (reuses the unused `.folder` kind and the `folder:<path>` ID). Explorer key scope covers `.folder` (`Keybindings.swift`). New setting `sidebar.visibleRecentFolders` (default 3) is the `.folders` group limit in `SidebarCloseUI.swift`. `MainAreaStore.File.recentFolders` is optional, so the version is unchanged. App: `openFolder(_:)` / `folderEntry(_:)` in `WorkspaceWindow.swift` (main/reference paths open their own entry). Folders live in `recentFiles`, with drop, restore, save and rename support, and are hidden from the list when the path is the main folder or a reference. Explorer folder rows get the drag overlay plus Open / Open as Popup (`FileExplorer.swift`). In Outline mode, a folder row click toggles it because the overlay covers the chevron. The unified input lists folders as `path/` (`QuickOpenFile.collect(_:folders:)`). Views that showed only main/reference explorers now check `showsExplorer`. Help: `docs/help/01-workspaces.md`. Skill: `references/splits-and-drag.md`. Tests: `Tests/EditorCoreTests/FolderEntryTests.swift`.
- **Verified** — `scripts/test.sh --filter 'FolderEntryTests|SidebarCloseTests|SidebarPinsTests|DynamicSidebarOrderTests|MainAreaStateTests|SettingsTests'` passed 67 tests. In `build/Pre.app` on `/tmp/pre-folder` (Columns mode): right-click `alpha` › Open showed a dynamic `alpha` entry with its explorer. `pointer.swift drag` of `beta` to the right edge split `pre-folder | beta`. ⌘L `gamma/` Return opened gamma. Right-click `delta` › Open left `delta, gamma, beta` in the sidebar, with alpha over the limit; `main-area.json` had `recentFolders` with all 4. Quit and reopen restored `delta` in its view and the same 3 rows. Quit Pre and verified it exited.
- **Note** — While the sidebar holds keyboard focus, its order is held (`heldSidebarOrder`). A folder opened from the explorer's context menu right after a sidebar click doesn't appear until focus leaves the sidebar, and files behave the same way.
- **Untested** — Outline and Icons modes for folder drag/click, renaming an opened folder on disk, a folder entry whose path later becomes a reference.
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

## Main and reference folder icons · 2026-11-25

- **Request** — Give the main project entry an icon that marks it as the main folder; references take the plain folder icon.
- **Changes** — `SmartEntry.Kind.symbolName` in `Sources/Pre/SmartEntrySidebar.swift`: `.mainFolder` → `square.grid.2x2` (tried `shippingbox` first; human found it a poor fit), `.referenceFolder` → `folder` (was `books.vertical`). Both have `.fill` variants for open entries.
- **Verified** — `scripts/build-app.sh`, then `open build/Pre.app --args -PreSidebarFixture overflow` and a cropped capture: `pre` shows the 2×2 grid, `swift-syntax` the folder. Quit Pre.
- **Needs human check** — The filled grid when the main folder is open in a view; whether the grid reads as "main project" (other candidates: `folder.badge.person.crop`, `macwindow`).
- **Next** — Resume PLAN step 18 as described in Current state.

## Single-click files in Projects · 2026-11-25

- **Request** — Apply Icons’ single-click file opening throughout the explorer.
- **Changes** — List, Columns and Outline in `Sources/Pre/FileExplorer.swift` use the shared pointer’s release action. Removed its obsolete double-click hook in `SmartEntrySidebar.swift` and updated workspace Help and the native-editor drag reference.
- **Verified** — Ran `scripts/build-app.sh`, opened a scratch folder in the signed bundle, and sent one mouse-down/up to sample.txt in each of Columns, List, Outline and Icons. Each showed the file’s contents in the editor accessibility text area. Used Back between checks.
- **Note** — Selection happens on press and opening on release. Dragging crosses the existing threshold and clears the pending click. Drag-to-split was not re-exercised in this step.
- **Next** — Resume PLAN step 18 as described in Current state.

## Drag files from Projects into splits · 2026-11-25

- **Request** — In the file explorer, allow dragging to open in split view like in the sidebar.
- **Changes** — `Sources/Pre/FileExplorer.swift`: file rows in all four modes get `fileEntryDrag`, which overlays `EntryDragPointer` with a `file:` entry (folders don't drag). `Sources/Pre/SmartEntrySidebar.swift`: `EntryDragPointer` gains `press` (select on mouse-down) and `doubleClick` hooks, since the overlay takes the List's left presses. `Sources/Pre/WorkspaceWindow.swift`: `drop(entryID:)` falls back to `droppedFile(id:)`, which lists a not-yet-listed file as a recent file. Help: `docs/help/01-workspaces.md`. Skill: `references/splits-and-drag.md` (why not SwiftUI `onDrag`).
- **Verified** — In `build/Pre.app` on this repo (Projects in Columns mode, below DESIGN.md): `swift scripts/pointer.swift drag 274 908 1534 311` dragged AGENTS.md onto DESIGN.md's right edge, which split into DESIGN.md | AGENTS.md, and the sidebar showed AGENTS.md focused. A single click on a row selected it (AX `AXSelectedRows`). A synthetic double-click on CLAUDE.md opened it and selected it.
- **Untested** — Outline and Icons modes, and the context menu on rows (a right-click passes through the drag view by design).
- **Needs human check** — A real trackpad drag from each explorer mode, and that keyboard selection and the List's row highlight still feel normal.

## Terminal selections as chat context · 2026-11-25

- **Request** — Commit the context menus, then suggest terminal selections as chat context like editor selections, with a very short preview.
- **Changes** — Committed context menus as `920d5a0`. `PreTerminalView` reports selection changes and exposes `selectedText`. `observeChatSelection` in `TerminalsUI.swift` (used for terminals and tasks) refreshes chat composers and `lastChatSelection`. `ChatSuggestions.swift` suggests a `.selection` attachment for a terminal or build with selected text. Its title is the view's name plus `ChatAttachment.preview` (first line, 12 characters, quoted). The context menu's selection actions use the same attachment. Updated the Chats guide and the agent-sessions skill.
- **Verified** — `scripts/test.sh --filter 'ChatAttachmentPreviewTests|ChatSessionsTests'` passed 17 tests. `scripts/build-app.sh` built the bundle. In `build/Pre.app` with `/tmp/pre-ctx`, I placed a zsh terminal beside a chat and drag-selected echoed text. An unpinned pill `zsh · “t build --co…”` appeared. Clicking to clear the selection reverted it to the `zsh` view pill. After reselecting, I focused the composer and sent a message. The archived user turn carried a `selection` attachment containing only the selected text. Quit Pre and verified it exited.
- **Needs human check** — Pill feel while drag-selecting. New output in a running terminal clears the selection (SwiftTerm), which drops the pill.
- **Next** — Resume PLAN step 18 as described in Current state.

## Terminal and task context menus · 2026-11-25

- **Request** — Add a context menu to terminals and tasks with relevant commands.
- **Changes** — `PreTerminalView.menu(for:)` in `TerminalController.swift` builds the menu with a new `ActionMenuItem` closure item. It offers Open `path:line` under the pointer, Copy, Paste (while the process runs), Select All, Clear Screen and Clear Scrollback. Terminals add Rerun for an exited command, New Terminal Here in the shell's current folder and Reveal in Finder. Tasks add Stop Task or Rerun Task, Show Problems and Edit Task…. Both add New Chat with Output/Selection and Add to Chat, with a submenu when several chats are active. `outputSelectionChatContext` in `ChatContextPicker.swift` builds the selection attachment. Updated `docs/help/04-terminal-and-tasks.md` and the native-editor driving reference.
- **Verified** — `swift build` and `scripts/build-app.sh` succeeded (ad-hoc signing). In `build/Pre.app` with a scratch folder `/tmp/pre-ctx`, used CGEvent right-clicks and cropped captures to check menus. Right-clicking `a.txt:1` in a zsh terminal showed Open a.txt:1, and choosing it opened a.txt at line 1. Paste was enabled at an idle prompt. A running shell task's menu offered Stop Task, Show Problems and Edit Task…. Stop Task marked the run Stopped, after which the menu offered Rerun Task and disabled Paste. New Chat with Output opened a chat with a pinned “Build · echo” pill. `allowsContextMenuPlugIns = false` removed the system AutoFill item. Quit Pre and verified it exited.
- **Needs human check** — Copy and New Chat with Selection with a real mouse selection. Add to Chat with several chats open (submenu). Context menu inside full-screen mouse-reporting programs (vim, less).
- **Next** — Resume PLAN step 18 as described in Current state.

## Step 17 follow-up · Keep suggesting new selections after a pin · 2026-11-25

- **Request** — Commit the pill styling, then keep suggesting new selections from a file with a pinned excerpt.
- **Changes** — Committed click-to-pin pills as `be7a616`. `ChatSuggestions.swift` compares live selection text against snapshots with the same path and line label. A pinned selection suppresses its duplicate and allows a different selection from that file. Updated the Chats guide and agent-sessions skill.
- **Verified** — `scripts/build-app.sh` built the bundle with ad-hoc signing. In `build/Pre.app`, pinned “alpha” in Example.txt and confirmed the duplicate suggestion disappeared. Selected “next line” on another line and then “beta” on the same line as “alpha”. Both appeared as unpinned suggestions alongside the pin. Sent a Fixture message and checked `.pre/chats/1.json`: “alpha” remained pinned and the user turn carried both “alpha” and “beta”. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 as described in Current state.

## Step 17 follow-up · Click context pills to pin · 2026-11-25

- **Request** — Commit the previous context changes, then replace the pin button with pill clicks and style unpinned context with a lighter fill and dashed border.
- **Changes** — Committed open-view context and default manual pins as `199da4d`. In `ChatsUI.swift`, the pill label toggles pinning through a plain SwiftUI button with an accessible action label. The × has its own hit area. Unpinned composer pills use a 5% fill and dashed stroke. Updated `docs/help/08-chats.md`.
- **Verified** — `scripts/build-app.sh` built the bundle with ad-hoc signing. Clicked the Beta.txt pill label in the bundle to pin it, clicked again to unpin it, then clicked × and confirmed the suggestion disappeared from that chat. A cropped dark-mode capture showed the solid pinned pills and the lighter dashed unpinned pill. Pre exited after verification.
- **Next** — Resume PLAN step 18 as described in Current state.

## Step 17 follow-up · Pin manual chat context by default · 2026-11-25

- **Request** — Start manually added chat context pinned.
- **Changes** — `ChatsUI.swift` shares pinning across explicit new-chat attachments, Add to Chat, the picker and Use Again. Repeated additions of the same snapshot reuse its pin. `FileBuffer.swift` passes the editor's selection or file explicitly from its New Chat context menu. Updated the Chats guide and agent-sessions skill.
- **Verified** — `scripts/test.sh --filter 'ChatArchiveTests|ChatSessionsTests|ChatProfilesTests'` passed 26 tests. `scripts/build-app.sh` built the bundle with ad-hoc signing. In `build/Pre.app`, picked Alpha.txt through **+**, saw its filled pin, sent a Fixture message and verified the pin remained in the archive. Used the editor's New Chat with Selection and Add to Chat menu actions to pin two distinct selections, then verified both snapshots were saved before the first message. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 as described in Current state.

## Step 17 follow-up · Open-view chat context · 2026-11-25

- **Request** — Automatically include selected text and other open views in chat. Add pin and dismiss controls.
- **Changes** — `ChatSuggestions.swift` derives sources from open panes and the popup, with editor selections first among suggestions. `ChatsUI.swift` captures snapshots when pinned or sent. Dismissals are per chat and clear when their source closes. Pins survive source closure and relaunch via `ChatSession.pinnedContext` and `ChatArchive` v2. Updated the Chats guide and agent-sessions skill.
- **Verified** — `swift build` passed. `scripts/test.sh --filter 'ChatArchiveTests|ChatSessionsTests|ChatProfilesTests'` passed 26 tests. `scripts/build-app.sh` built the bundle with ad-hoc signing because the local signing identity was absent. In the bundle, restored a scratch layout with Alpha.txt and Beta.txt, selected line 2 in Alpha, and pressed ⌘K. Both context pills appeared. Changing the selection updated Alpha’s line label. Pinned Alpha, dismissed Beta and sent with Fixture. The archived turn contained only the Alpha selection. Relaunched and saw the pin, dismissed Beta and closed its pane with ⌘W, then opened Beta via ⌘L from Alpha’s pane. Beta returned as a suggestion and the next archived message contained both the original Alpha selection and Beta’s text. Removing the pin cleared it from the archive. Quit Pre and verified it exited.
- **Note** — Views without a text snapshot contribute their title. On-device prompts use the existing context budget. This step exercised the fixture adapter.
- **Next** — Resume PLAN step 18 as described in Current state.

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
