# Pre design

This is a high-level design. It covers direction, structure and principles. Specific details (shortcuts, sizes, exact states, schemas) are decided when each feature is built in its PLAN.md step and recorded there.

**Status**: **Decided** items are agreed. **Proposed** items are open for discussion.

## Premise

In agentic work, a developer spends less time typing and more time **directing** tools, **supervising** their progress, **reviewing** what changed and **integrating** it (build, commit). Pre is organized around the questions the user keeps asking:

- Is anything happening, and does anything need me?
- What changed, and who changed it?
- What does the code say?
- What should happen next, and which tool should do it?

## Design goals

- **Minimalist and intuitive.** Content over chrome. Each concept has one home. Status appears where the eye already is.
- **Native macOS.** Use system controls, materials, menus and conventions (Finder, Xcode, Safari) before custom UI.
- **Gestures first, never gestures only.** Two-finger trackpad swipes are the primary way to navigate. Mouse, keyboard and menu equivalents always exist.
- **Most-used visible, rest on demand.** Frequently used surfaces stay visible with no toggling. Other surfaces appear when they have something to show.
- **The right AI tool for each task, with little friction.** Choosing a tool and attaching context should take almost no steps.
- **Human in the loop by default.** On out of the box; the human can choose to relax it.
- **Built to change.** New AI capabilities should fit in without a redesign.

## Window layout

**Proposed (leading direction).** The window is built from three base elements: the **left panel**, **main content** and a **unified input**. There are no tabs anywhere. The left panel lists files, changes and sessions, so it does the job tabs would do.

```
┌──────────────┬──────────────────────────────────────────────────┐
│ Left panel   │ Toolbar · activity                                │
│ [Fil|Chg|Ses]├────────────────────────┬─────────────────────────┤
│              │ Main content (editor)  │ Main content (chat)     │
│ Live         │ header: Parser.swift   │ header: Review parser   │
│ Active       │                        │                         │
│ Recent       ├────────────────────────┴─────────────────────────┤
│              │ Main content (terminal) · header: dev server     │
│              ├──────────────────────────────────────────────────┤
│              │ Unified input                                    │
└──────────────┴──────────────────────────────────────────────────┘
```

(The panel here shows the Sessions page, because the focused split is the chat.)

### 1. Left panel

One panel on the left, visible by default. **Decided**: a native Finder-style source list. It can be hidden from the View menu, the toolbar or a shortcut, and the window remembers whether it is shown. It has three pages, switched by a control at its top. The Files and Sessions pages are organized the same way.

- **Files page.**
  - **Unsaved**: files with unsaved edits. They stay until saved or discarded.
  - **Active**: files shown in main content.
  - **Recent**: files viewed earlier, by last use.
- **Sessions page.** Chats and terminals.
  - **Live**: running chats and terminals, and anything waiting for approval (first). They stay until they finish or are closed, the way an unsaved file stays until saved.
  - **Active**: chats and terminals shown in main content.
  - **Recent**: finished or closed chats and exited terminals, by last use. Selecting one reopens it: a chat resumes its conversation, and a terminal shows its saved output with "New Terminal Here".
- **Changes page.** Uncommitted changes (staged, unstaged, untracked) on top and recently committed changes below. Selecting one shows its diff in main content.
- **Each item appears once.** An item that is both unsaved (or live) and shown is listed under Unsaved (or Live) and marked as shown, so rows don't move when focus changes between splits.
- **The page follows focus.** When focus moves to a split, the panel switches to the page for that content: Files for an editor, Changes for a diff, Sessions for a chat or terminal. The user can still pick a page by hand; it stays until focus moves to content of a different kind. The panel does not switch while the user is working in it.
- **Page switcher badges.** The switcher shows the count of unsaved files on Files, uncommitted changes on Changes and a "needs you" mark on Sessions, so they are visible from any page.

### 2. Main content

Everything that can be looked at: code editor, file change preview (diff), chat conversation, terminal, and future content types.

- Main content can be split, so several items are visible at once (for example, a file beside the chat that is editing it, with a build terminal below).
- Each split shows one item at a time, with a small header naming it and showing its state (unsaved, running, waiting for approval, exited). There are no tabs; switching goes through the left panel.
- Showing a different item in a split does not end the one it replaces. A running terminal or chat keeps going and stays under Live.
- A new chat, "New Terminal" or a stateful command from the input shows in the focused split of the same kind, or in a new split if none is shown.
- **Needs you.** An item waiting for approval may not be on screen. It is listed first under Live on the Sessions page, marked on the page switcher and shown in the toolbar activity area.
- New content types slot into the same model.

### 3. Unified input

Always visible. It takes chat messages, terminal commands, commit messages and app commands.

**Decided**: the input stays always visible. A popup opened by pressing Cmd was considered and set aside: it saves space, but chat follow-ups would need a summon each time, it is hard to discover, and a lone Cmd press triggers by accident.

- One place to say what should happen next, whatever tool does it.
- The code editor keeps its own text input.
- **Unified input and existing terminals are separate.** The unified input never types into a terminal that is already open. An open terminal is used by clicking into it and typing directly, including full-screen programs (`vim`, `less`), password prompts, REPLs, Ctrl-C and shell tab completion.
- **Two kinds of terminal command.** Each command from the input runs once, starting in the workspace folder with the user's login-shell environment. Shell state such as `cd`, `export` or an activated virtualenv does not carry between commands; for that, the user opens a terminal with "New Terminal" and types in it.
  - **Short commands** (`git log -5`, `ls`, `swift --version`) just need their result shown. The result appears next to the input without opening a terminal or taking a split, and goes away when the user moves on. A short command that takes longer than expected or fails keeps its output reachable.
  - **Stateful commands** (`python`, `ssh host`, a dev server, a long build) enter a state worth keeping. They open a new terminal in main content, keep their output, exit code and Rerun after exit, and take keyboard focus if they are interactive.
- **Intent is assumed known.** For now the design assumes the input always knows whether text is a chat message, a short command, a stateful command, a commit message or an app command. How it knows is deferred.

### Supersedes

Where they conflict, this layout replaces the earlier proposals: tabs of any kind, the right-hand agent inspector, the bottom terminal pane and a separate right-hand Sessions panel. Chat and terminal are main content, and the left panel's pages replace tab strips.

### Open details

Recommended defaults for each are in "Review of the three-element layout" under Suggestions for discussion.

- **Input intent (deferred).** How the input tells a chat message from a short command, a stateful command, a commit message or an app command. To be discussed later; until then the design assumes it knows. Also which chat receives a message when several are open.
- **Terminal runs.** Whether commands use an interactive shell (`zsh -i -c`, so aliases and functions load) or a plain login shell, and whether they start in the workspace folder or the current file's folder. Where a short command's result appears (a strip above the input or a popover), how long it stays, and whether past short commands are kept in a history. What happens when a short command turns out to be long-running or asks for input (for example, promote it to a new terminal). Stateful runs share the process runner and output view with tasks (PLAN.md step 14).
- **Opening rules.** Which split a selected item replaces, how to open into a new split, and whether each split keeps back/forward history.
- **Changes.** How the Changes page relates to agent runs: the working tree there, and each run's unreviewed edits reviewed from its chat, or both on the Changes page.
- **File discovery.** Where the folder tree and a quick file finder live, since the Files page lists only unsaved, active and recent files.
- **Page following.** Exactly when the panel switches pages (focus change, a new item shown, an approval arriving) and how a manual choice is kept, so the panel never moves under the pointer.
- **Narrow windows.** How splits and the left panel give way in a half-width window or a tiled layout.

## Interaction

- Two-finger swipes do navigation: back and forward, and between changed files. Motion follows the fingers and can be cancelled midway.
- Gestures respect the system's settings and Reduce Motion.
- Every gesture also has a mouse, keyboard and menu equivalent.
- Shortcuts follow Mac and Xcode conventions.
- Row actions appear on hover and in context menus, not as permanent buttons.

## AI model

- **Concepts (Proposed).**
  - **Providers**: installed agent CLIs.
  - **Profiles**: named presets of provider, model, autonomy and instructions, stored as data the user can edit.
  - **Threads**: conversations, managed like an inbox (running, needs you, ready for review, done).
  - **Runs**: one agent turn each. Each run produces a **change set** that can be reviewed and reverted without Git.
- **Different tools for different tasks.** The user can pick a profile on any message. Contextual actions ("fix this error", "review these changes", "ask about this selection", "draft a commit message") start a thread with the right profile and context already attached. Switching tools carries context over explicitly and visibly.
- **Fewer manual steps.** Context is attached automatically and shown, so the user removes what they don't want instead of collecting what they need. Follow-ups can be queued, reviews are offered when a run finishes, and the user is notified instead of having to watch.

## Human in the loop

On by default; the human can choose to turn it off.

- **Default.** Agents ask before consequential actions. Their edits are reviewed before a thread is considered done. Git and remote actions (commit, push, PR) are the human's. Provider permission settings are respected.
- **Relaxing.** The user can grant more autonomy, up to fully autonomous runs, at whatever scope they choose (thread, profile, workspace, global).
- **Fixed rules, whatever the setting.**
  - Only an explicit human choice relaxes a safeguard. Pre, an agent or a repo's configuration never does it on their own.
  - The current autonomy level is always visible.
  - Stopping is always one step away.
  - Agent changes can always be reverted.

## Built to change

- The UI shows what each provider says it can do, rather than assuming a fixed feature set.
- Unknown agent output still appears in a generic form, so new features are usable before they get a dedicated design.
- Profiles, panel sections and main content types are extensible lists, not a hard-wired layout.
- Pre doesn't duplicate configuration the providers own (models, tools, rules). Where a provider already offers a feature, Pre shows it rather than rebuilding it.
- A shared agent protocol (such as ACP) is a possible route to supporting many agents later.

## References

- **VS Code**: an agent sessions list and chat in a side panel.
- **Cursor**: a per-message model picker and agents as work items.
- **Zed**: a quiet, keyboard-first UI, multi-file review and external agents via ACP.
- **Kiro**: plans and specs as files that can be reviewed.
- **Finder and Xcode**: source list, navigators, inspector and activity area.
- **Safari**: swipe navigation.

Common things to avoid: dense status bars, panels nested inside panels, non-native chrome, and an editor that becomes secondary to chat.

## Open questions

1. The three-element layout: its open details above (input intent, terminal runs, opening rules, changes, file discovery, page following, narrow windows).
2. Default autonomy level, and which profiles ship built in.
3. Parallel agents: whether to isolate them (for example, Git worktrees) and when.
4. Terminal scope (PLAN.md step 13), now shaped by the unified input.

## Suggestions for discussion

These are proposals for a first prototype, written before the three-element layout. Where they assume tabs, an agent inspector or a bottom terminal pane, the layout above takes precedence. The Threads list suggestion lives on as the Sessions page. Their points about status, focus, review and unsaved buffers still apply.

### Review of the three-element layout

Overall the layout holds up. Every kind of thing has one home: the left panel lists files, changes and sessions, main content shows things, the input is where you type. Nothing needs tabs because the panel already lists everything, organized the same way for files and sessions. The unified input is the most valuable piece and the riskiest. Settle these before building:

- **Input intent (deferred).** Guessing between shell and chat from the text is unreliable (`make test` versus "make the tests pass"). A wrong guess either runs an unintended command or wastes an agent turn. Options for later: a prefix such as `$`, a mode switch, or detection that shows "Run in new terminal" or "Send to chat" before Send with a one-key switch. The current design assumes the intent is known.
- **Terminal runs.** Keeping the unified input out of existing terminals removes the need to track shell state, and a terminal stays an ordinary terminal. Short commands showing their result next to the input keep quick lookups from filling main content and the Sessions page. Stateful commands behave like tasks: a new terminal under Live, with output, exit code and Rerun kept after exit. Even with intent assumed known, a command's behaviour can change after launch. Promote a short command to a terminal if it keeps running past a few seconds or waits for input, so nothing is lost or stuck.
- **Editor and input switching.** The user types in both constantly. Give one shortcut that toggles between them, and make Esc return to the exact editor position.
- **Two meanings of "changes".** Uncommitted Git changes and one agent run's changes overlap but differ. The Changes page shows the Git working tree and recent commits. Review each run's unreviewed edits from its chat, and link from there to the same files on the Changes page.
- **File discovery.** Unsaved, active and recent files are all files already opened. Keep a folder tree (a section or mode of the Files page) and a quick file finder, which could run through the input as `/open`.
- **Opening rules for splits.** Clicking a row replaces the focused split, Option-click opens it in a new split, and each split remembers back and forward. That gives the two-finger swipe one clear meaning.
- **Row states.** A row shows its state (unsaved, running, waiting for approval, idle, exited) without changing order while the user moves through the list. An approval request marks the row, the page switcher and the toolbar activity area without taking focus.
- **No tabs, a page that follows focus.** One list per kind of content, organized the same way for files and sessions, is simpler than tabs plus a list: nothing is listed twice and there is no tab management. A page that follows focus means the list next to the content is usually the relevant one. Two risks: the panel changing while the user reaches for it (switch only on a focus change, never while the pointer or keyboard is in the panel), and items of the other kind being out of sight (the page switcher badges and the toolbar activity area must reliably answer "does anything need me?"). Switching between two running terminals takes a trip to the panel; give "previous item" a shortcut, as suggested for files.

### Keep the developer’s place

- Start with a source list that switches between Files, Changes and Threads. Keep each list’s selection, scroll position and expanded folders when switching. Try History inside Changes first. Give it a separate destination if browsing commits becomes frequent.
- Give “Now” a specific job. If a run needs approval while the developer is editing, show a toolbar item such as “1 approval needed”. Activating it opens the request and identifies the thread. Closing it returns focus to the same insertion point. Try this before reserving permanent sidebar space for activity.
- Open the agent inspector beside the editor when the user asks about a selection. Keep it closed on first launch. Offer “Open Thread in Tab” for sustained conversation or a narrow window. Both views share one draft and one transcript. An incoming reply should never switch the active tab.
- Use tabs for things people expect to return to, such as an edited file or a run under review. Previewing six files in Changes should take one review tab with Previous and Next controls. Keep live task output in the bottom pane, with links that open the relevant source line.
- Give a horizontal swipe one meaning per surface. Start with Back and Forward in the centre and use explicit controls for changing sidebar pages and stepping through a diff. Test horizontal scrolling on a long line of code before assigning any navigation gesture there. Make row actions reachable from keyboard focus as well as hover.

### Make delegation predictable

- Let a first-time user send a selection with an installed provider before asking them to create a profile. Remember their choice per workspace. Show the file and selected lines beside the draft as removable attachments. On a provider switch, preview exactly which transcript excerpt and attachments the next provider will receive.
- Start with one supervised preset. Before Send, describe its effective permissions in ordinary language, including whether edits can happen immediately and which actions can prompt. Base that description on capabilities verified for the installed provider. If the provider cannot enforce a requested restriction, explain that before launch and let the user choose how to proceed.
- Show separate answers to “Is it running?” and “Have I reviewed its edits?” A stopped or failed run can still have changes worth reviewing. Keep its transcript, changed files and last reported action reachable together after Stop.

### Design review around overlapping edits

- Distinguish a run’s review from the workspace’s Git changes. For example, if a developer had already edited a file before sending a prompt, the run review should start at the pre-run version. Git Changes should still show everything available to stage. Label a change “observed during this run” when its author is uncertain.
- Narrow the promise that agent changes can always be reverted. Preserve recoverable file versions and make a clean revert one action. If the developer edits the same lines afterward, show the pre-run, post-run and current versions and let them resolve the overlap without losing later work. Spell out which effects file recovery covers.
- Begin with one writing run per workspace and queue a second one with a visible reason. Revisit isolated parallel runs when users need two independent changes underway. Any worktree design should explain where the result lives and how the developer brings it back, including what happens to pre-existing uncommitted edits.

### Test the layout before settling it

- Start with streamed task output, Stop, Rerun and clickable error locations. Decide the embedded terminal’s scope after trying a task that genuinely needs interactive input. A compiler error link and an interactive shell have different focus and keyboard requirements.
- Try the same short workflow in a wide window and a half-width window. Select a function, ask for an edit, keep typing elsewhere, answer an approval, review two changed files, run a build and jump to its first error. Check whether the user can identify which run needs them, recover their original editing position and explain exactly what they are about to commit. Use the first point of confusion to decide which surface to change.

### Try Recents and Pins for files

Opening a file replaces the file in the editor. Show its name and folder in the editor header and make the header open a keyboard-searchable file switcher. Put Pins first in a stable order, followed by recent files ordered by last use. Offer Pin and Unpin directly in the switcher. Keep the folder tree available for discovery. This gives a file opened for a quick lookup no permanent cost in window space.

- Give “previous file” a single shortcut so someone comparing two files can switch back and forth without opening a list. Restore the selection and scroll position for each file.
- Keep unsaved buffers when switching files. Mark them in the header and switcher, and keep them reachable even after they age out of Recents. Clearing Recents only clears navigation history. Closing the workspace still offers Save, Discard and Cancel for outstanding edits.
- Keep terminal tabs as a separate proposal. Each can identify a live shell with its own working directory and command history. Opening another source file leaves the selected shell in place.
- Try opening twenty files while tracing a call, pinning two that matter, and returning to an unsaved edit from the beginning. Check whether the user can find all three without cleaning up afterward. Also try a side-by-side comparison to see whether a second editor pane is needed.

### Try one Threads list for chats and terminals

Group chats and terminal sessions by activity in the Threads sidebar. Give each row a type icon and a recognizable title, such as “Review parser changes” or “zsh · frontend”. Selecting a row returns to its own surface, with the draft and transcript for a chat or the live terminal and scrollback for a shell.

- **Active** includes running chats, chats waiting for approval or review, and live terminals even when the shell is idle at a prompt. Label the actual state on the row. Bring requests needing a decision to the top without moving keyboard focus.
- **Recent** includes settled chats and exited terminals. Sending a follow-up moves a chat back to Active. Selecting an exited terminal opens its saved output with an explicit “New Terminal Here” action that starts a fresh shell in the recorded directory.
- Keep file navigation independent. Selecting a terminal reveals the bottom pane while keeping the current file in view. Start with the sidebar as the session switcher and try two shells side by side in the workflow before deciding whether local terminal tabs earn their space.
- Test with a long-running build, an idle shell and a chat waiting for approval. Can the user recognize which needs a decision, switch shells quickly, and find the build output after the shell exits? If people overlook terminals under “Threads”, try “Sessions” as the sidebar label.

### Try Active and Recent as a shared tab list

Treat the two sidebar sections as vertical tabs for the workspace. Selecting a file, chat or terminal brings its surface into focus. Keep the Active section visible above the scrollable Recent list.

- **Active** shows the current file, every file with unsaved edits, active threads and live terminals. A quick file lookup takes one slot. When another file opens, the previous clean file moves to Recent. A dirty file stays in Active until it is saved and is no longer current.
- **Recent** mixes previously viewed files, settled threads and suspended or ended terminal sessions, ordered by last use. Each item appears once. Keep the earlier Pin action available for files the user wants to find again.
- Keep row order stable while the user is navigating. Use distinct indicators for selection, unsaved edits and an approval request. Selecting a terminal can focus the bottom pane while the current file remains visible.
- Switching away leaves a live terminal running in Active. If explicit suspension is supported, label that state “Suspended” and offer Resume. Label an ended shell “Exited” and reopen its output.
- Prototype the sidebar tabs first. Try a horizontal strip for pinned items only if frequent switches still take too much effort. Test by opening ten files while a build runs, leaving two edits unsaved, then switching to an approval and back. Check whether every unfinished item is reachable without closing tabs.
