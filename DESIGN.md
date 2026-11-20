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

```
┌──────────────┬──────────────────────────────────┬──────────────┐
│ Sidebar      │ Toolbar · activity                │              │
│              ├──────────────────────────────────┤  Agent       │
│ Now          │ Tabs                              │  (inspector) │
│ ──────────   │                                   │              │
│ Files        │ Editor / diff / review / thread   │              │
│ Changes      │                                   │              │
│ History      ├──────────────────────────────────┤              │
│ Threads      │ Terminal & output (on demand)     │              │
└──────────────┴──────────────────────────────────┴──────────────┘
```

- **Sidebar (left).** **Decided**: a native Finder-style source list.
  - **Proposed** structure: separate pages for Files, Changes, History and Threads, plus a "Now" area that is visible whenever something is running or needs the user.
  - Pages keep each list short; a single long list would mean constant scrolling.
- **Centre (Proposed).** Everything that can be opened is a tab: files, diffs, agent change reviews, threads, commits and output. New content types slot into the same model.
- **Agent (right, Proposed).** A system inspector showing the current thread and a composer. A thread can also open as a full tab.
- **Terminal and output (bottom, Proposed).** Hidden until needed. Its scope is set by PLAN.md step 13.
- **Status (Proposed).** An Xcode-style activity area in the toolbar replaces a dense status bar. When the user is in another app, notifications and a Dock badge say "needs you".

## Interaction

- Two-finger swipes do navigation: back and forward, and between sidebar pages and changed files. Motion follows the fingers and can be cancelled midway.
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
- Profiles, sidebar pages and tab types are extensible lists, not a hard-wired layout.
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

1. Sidebar: separate pages plus a "Now" area, or one Finder-style list of sections?
2. Agent home: the right-hand inspector, or centre tabs as the default?
3. Default autonomy level, and which profiles ship built in.
4. Parallel agents: whether to isolate them (for example, Git worktrees) and when.
5. Terminal scope (PLAN.md step 13).

## Suggestions for discussion

These are proposals for a first prototype. Every choice above, including the source-list sidebar, is open to reconsideration.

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
