# Pre design

This is a high-level design. It covers direction, structure and principles. Specific details (shortcuts, sizes, exact states, schemas) are decided when each feature is built in its PLAN.md step and recorded there.

**Status**: **Decided** items are agreed. **Proposed** items are open for discussion. **Deferred** items are set aside for a later discussion.

**Version 1 (2026-11-21, decided).** The human finalized the high-level layout: one sidebar of smart entries with a unified input box at its bottom, and a main area. On 2026-11-22 the human moved the unified input box to the main area's title bar. Version 1 replaces both earlier layouts: the three-element layout (left panel with Files, Sessions and Changes pages, at commit `67246a4`) and the uncommitted draft that had fixed sidebar sections, a Suggested list and click open modes (popup, replace, split). Where they conflict with this document, this document wins.

**Revision (2026-11-21).** The human dropped Workspaces (saved main-area layouts) as not useful enough. Worktrees take their place as a lower-priority persistent entry (§3).

## Premise

In agentic work, a developer spends less time typing and more time **directing** tools, **supervising** their progress, **reviewing** what changed and **integrating** it (build, commit). Pre is organized around the questions the user keeps asking:

- Is anything happening, and does anything need me?
- What changed, and who changed it?
- What does the code say?
- What should happen next, and which tool should do it?

Everything the user can look at is a smart entry in one sidebar. A curated algorithm decides what shows up and in what order. An on-device model helps in two places only: interpreting free-form intent in the unified input box's popover sheet (its intent preview), and optionally boosting the sidebar ranking.

## Planning, project management and review

**Decided.** Pre should help a developer decide what to build, keep track of the project across sessions, and judge whether the work achieved its goal.

- **AI-assisted planning.** Bring a goal to a coding agent and work out a plan together. The agent can surface open questions, suggest an order of work and propose how to tell when a step is done. The developer can revise the plan before choosing a step to delegate.
- **Project management.** When returning to a project, the developer should be able to see the agreed goal, current priority, blocked work and next decision without reconstructing them from chat history. When priorities change, unfinished work stays visible.
- **Review.** Carry the intended outcome into the review. Use the diff and verification result to decide whether the step is complete, needs another pass, or changes what the project should do next.

### Reviewing an agent’s work

**Decided.** When an agent changes code, the developer should be able to follow one question through the workspace. From “What did I ask for?” in the chat, open the run’s diff, inspect the relevant code, and see the result of a build run to check that work. The developer should have enough context to accept the change, ask for a revision, or keep investigating. A run can finish while that decision is still pending.

- **Keep the developer’s place.** After inspecting a diff or build failure, the developer can return to the file and passage they were editing, even if the agent has since touched a dozen files and the sidebar has reordered.
- **Make the first session work with clicks and the unified input.** Opening work, reviewing it and returning to the editor should be discoverable on first use. Gestures, remembered placements, Just type and the intent preview can speed up a familiar workflow.

## Design goals

- **Minimalist and intuitive.** Content over chrome. Each concept has one home. Status appears where the eye already is.
- **Native macOS.** Use system controls, materials, menus and conventions (Finder, Xcode, Safari) before custom UI.
- **Smart by default, predictable always.** Curated rules arrange and suggest, and the model only refines them. The user can always see why, override it, and get the same result from the same action.
- **Gestures first, never gestures only.** Two-finger trackpad swipes are the primary way to navigate. Mouse, keyboard and menu equivalents always exist.
- **Most-used visible, rest on demand.** Frequently used surfaces stay visible with no toggling. Other surfaces appear when they have something to show.
- **The right AI tool for each task, with little friction.** Choosing a tool and attaching context should take almost no steps.
- **Human in the loop by default.** On out of the box; the human can choose to relax it.
- **Built to change.** New AI capabilities should fit in without a redesign.

## On-device model

**Decided.** The interface model is Apple's on-device Foundation Model, version 3 (AFM3), used locally through the Foundation Models framework. No workspace content leaves the Mac for these decisions. Coding agents (Claude Code, Codex) are separate and keep their own providers.

- **Where it is used.** Only two places: the unified input box's **intent preview** in its popover sheet (always confirmed by the user before anything happens), and an **optional smart boost** to the order of non-persistent entries. Deterministic search and command matching in the unified input box never wait on it.
- **Proposed: model size.** Either the 3B or the 20B variant. The 3B runs on more Macs and responds faster; the 20B should judge intent better. Confirm the macOS release, the API and the eligible Macs for each before step 1, and record the deployment target in PLAN.md Foundation.
- **Model unavailable.** The model can be off even on a supported Mac (Apple Intelligence disabled, region or language unsupported, still downloading, low power). Ranking then uses the curated algorithm alone, and the **intent preview is omitted** from the input box's popover sheet (with a short note when the query doesn't match deterministic results) until the model is back. Editing is never blocked.

## Window layout

**Decided.** Two parts fill the window: one **sidebar** on the left and the **main area** for the rest. There are no tabs and no sidebar pages.

**Decided (2026-11-22).** The main area's title bar holds the unified input box in the center, so it stays in view when the sidebar is collapsed. Like VS Code's command center, the idle box shows the window title, so the title isn't repeated beside it. It has no icon: a magnifier would undersell it, and a ⌘ always in the title bar looked out of place. Clicking outside it ends editing and keeps the text; Esc clears it.

**Deferred.** Whether there is a status bar, and what else the title bar holds.

```
┌─────────────────────────┬──────────────────────────────────────────┐
│ ● ● ●               ▯   │          ╭─────────────────────────╮     │
│                         │          │           pre           │     │
│                         │          ╰─────────────────────────╯     │
│ ╭─────────────────────╮ │  ┌───────────────────┬─────────────────┐ │
│ │ pre                 │ │  │ Parser.swift      │ Chat: Fix parser│ │
│ ╰─────────────────────╯ │  │                   │                 │ │
│ ╭─────────────────────╮ │  │                   │                 │ │
│ │ Changes           3 │ │  │                   │                 │ │
│ ╰─────────────────────╯ │  ├───────────────────┴─────────────────┤ │
│   Fix parser       ⏳   │  │ Terminal: swift build               │ │
│   zsh · ~/pre           │  └─────────────────────────────────────┘ │
│   swift build      ▶    │                                          │
│   Lexer.swift           │                                          │
│   Tokens.swift      M   │                                          │
│   Chat: Add tests       │                                          │
│   a1b2c3 Fix lexer      │                                          │
└─────────────────────────┴──────────────────────────────────────────┘
```

(Every row is a rounded-rectangle smart entry; only two are drawn as boxes to keep the sketch readable.)

### 1. Sidebar

**Decided.** The sidebar holds only **smart entries**: rounded rectangles, like a Finder sidebar item in macOS 27. **Anything that can open in the main area is a smart entry**: files, folders, the file explorer, changes, diffs, chats, terminals, builds, commits, worktrees and future content types. Each entry carries its own state badge (unsaved, running, needs you, change count).

Nothing else lives in the sidebar: no section pages, no toolbars, no input box.

### 2. Smart entry interactions

**Decided.**

| Action | Result |
| --- | --- |
| **Click** | Opens the entry in the main area as a view, at its remembered location. |
| **Drag into the main area** | Drop zones on the target view: **center** replaces that view; **top**, **left**, **right** or **bottom** splits it on that side. The location is remembered for the entry, and the next click opens it there. |
| **Swipe right on a sidebar entry** | If the entry is only in the sidebar, its row transforms into a popup. Right swipe is disabled on the row of an open view. |
| **Swipe right on the popup title bar or blank area** | The popup expands smoothly into its pane, using the same placement as the Expand button and ⌘Return. |
| **Swipe left on a view title bar** | That view becomes a popup. Expanding it restores its place in the split if the layout still permits. |
| **Swipe left on the popup title bar or blank area** | The popup minimizes into its sidebar row. Its entry stays available there with its edits and ongoing work. |
| **Swipe left on a sidebar entry** | **Closes** the entry with a sliding animation. Its view closes, and the entry leaves the sidebar. A persistent entry becomes hidden; a non-persistent entry is dismissed. An entry with live work asks for confirmation first (see below). |

- **Gesture targets.** The starting point determines the action. While a popup is open, “blank area” means anywhere in the window outside the popup, including another pane, the popup’s own sidebar row, or another sidebar entry. The popup body keeps its content gestures.
- **First open.** Each entry type has a default location for its first open (for example, files next to the sidebar). The defaults per type are set when each type is built, in its PLAN.md step.
- **Location memory.** After that, each entry remembers where in the main area it was last placed, and a click reopens it there. Memory is per workspace and stored in `.pre/`.
- **Confirm before closing live work.** Closing from the sidebar asks first on anything running or unsaved (an unsaved file, a running terminal or build). An idle terminal closes without asking.
- **Row appearance during a swipe.** The sidebar and popup transition share one layout for the icon, title, detail and badge. The native list owns selection and keyboard navigation. The active popup’s sidebar row fades quickly to the system’s gray selection color and stays gray regardless of keyboard focus. Expanding or minimizing restores the native focus-dependent highlight.
- **One place at a time.** An entry is either a view in the main area or a popup, never both. Its sidebar row stays visible in the same position while the entry is open as a popup or a pane.
- **Undo a sidebar close.** With no popup open, a right swipe immediately after closing a sidebar entry (pointer unmoved, or on blank sidebar area) undoes it. ⌘Z does the same. Until then the closed entry's row stays in place, so the undo swipe can't land on a neighbor.
- **Closed by swipe means "not now".** A view closed by a left swipe is not added to recently closed views. Closing a view any other way is.
- **Equivalents.** Every gesture has a context-menu, keyboard and menu equivalent (Open, Open as Popup, Expand to View, Minimize to Sidebar, Close or Hide), per the design goals. Drag has a menu equivalent for "split to the left/right/top/bottom of the focused view".

### 3. Persistent smart entries

**Decided.** Always available by default, and always listed at the top of the sidebar. Including, but not limited to:

- **Folders**: the window's **main folder**, named after the folder, then one entry per **reference folder**. Click one to open its file explorer.
- **Changes**: the workspace's Git changes.
- **Worktrees** (Proposed, lower priority): the Git worktrees of the main folder's repository, so separate lines of work (a branch, an isolated agent run) can be reached without leaving the window.
- **Active chats**: agent conversations in progress.
- **Terminal sessions**: running terminals.
- **Running builds**: builds and tasks in progress.

Rules:

- **One main folder, any number of references.** A window has one main folder, the first one opened. It owns Git, `.pre/` (layouts, location memory, tasks), and the default folder for terminals, builds and agents. Reference folders are for reading and editing code next to it. They have no Git or tasks of their own, agents can be given them as extra folders, and the list is saved in the main folder's `.pre/`. Open Folder starts a new window; Add Reference Folder adds to this one. A left swipe on a reference removes it from the window, not from disk.
- **`.pre/` is personal.** It holds machine-specific state (absolute paths, layouts, location memory, tasks), so it is hidden in the file explorer and kept out of Git by default (a setting turns this off). Shared, committed configuration is a later decision.
- **Home.** With no folder open, the folders' place is taken by **Home**: open a folder, or pick a recent one. Once a folder is open, Home is no longer pinned but stays reachable from the menu bar and the unified input box.
- **Hide with a left swipe.** Any persistent entry can be hidden. A hidden entry is brought back from the unified input box (search for it).
- **Always in the menu bar.** Every persistent entry is also reachable from the menu bar, hidden or not, so the menu is a stable map of the app.
- **One list, persistent entries first.** Persistent entries keep a stable order at the top; only the non-persistent entries below reorder with activity. **Negotiable:** whether a divider separates the two.

### 4. Non-persistent smart entries

**Decided.** Entries that come and go with activity, listed below the persistent entries. Including, but not limited to:

- **Recently closed views** (not those closed by a left swipe).
- **Recently edited or changed files** (by the user or an agent).
- **Past chats.**
- **Git commits.**

**Ordering.** Whether an entry turns up, and in what order, is decided by a **curated algorithm**: deterministic, explainable signals such as recency, frequency, Git status, agent activity and errors in output. **AFM3 is an optional smart boost**: it can reorder the curated candidates, never invent entries, and can be turned off.

**Proposed** (carried over, to settle in the prototype):

- **Rows don't move under the user.** Reordering waits until the pointer and keyboard are outside the sidebar, and is animated (a crossfade with Reduce Motion).
- **Why is this here?** Each non-persistent entry can show a one-line reason ("edited by Fix parser 2 min ago").

### 5. Unified input box

**Decided.** The single place to type commands, searches and free-form intent, centered in the main area's title bar and focused from anywhere with ⌘K or by Just type. It has the main area's width for its results and stays in view when the sidebar is collapsed. Typing opens a popover sheet anchored to the box that combines two layers:

- **Instant deterministic results (no model).** Searches smart entries (including hidden persistent entries and anything not currently shown), creates smart entries (new file, chat or terminal), and executes commands, ordered by a curated algorithm. Because AFM3 is not in the loop for these matches, results are instant and predictable.
- **Just type.** Typing while no text input has focus focuses the box and keeps what was typed, so lookup never needs ⌘K first. Keys a focused view handles itself (the editor, a terminal, a view's own shortcuts) never reach it, and Esc returns focus to where it was.
- **Intent preview (AFM3).** For free-form text, AFM3 interprets the intent (chat message, terminal command, commit message, app action), displays its proposed interpretation and target directly in the popover sheet, and acts only after the user confirms. A prefix (`$`, `/`) can force the intent without waiting on the model.
- **Model unavailable.** When AFM3 is unavailable, the deterministic results work unchanged and the intent preview section in the popover sheet is omitted (with a brief explanation if no deterministic result matches).

### 6. Main area

Everything that can be looked at: code editor, diff, chat, terminal, file explorer, Changes, and future content types.

- **Views and splits.** Views tile the main area. Dragging an entry onto a view's drop zones replaces or splits it (see Smart entry interactions).
- **Popups** share a container with the tiled views and float one layer above them. The same card moves between its popup frame and pane frame.
- **Proposed.** Each view has a small header naming the entry and its state, and keeps its own Back and Forward history for the two-finger swipe inside the view body.

### Terminal lifetime

**Proposed** (carried over). Running terminals appear as terminal-session entries. A shell the user ends leaves the sidebar; a command that ends on its own (a build, a test run) stays marked Exited with its exit code, output and Rerun until closed. Past terminals are saved to an archive reached by searching from the unified input box, never shown as everyday entries. What is saved, retention, search and reopening are to be discussed. Agents' own commands belong to their chat's transcript.

## Intelligence

| Decision | How it is made | Model role | Without the model |
| --- | --- | --- | --- |
| Non-persistent entries: which turn up, in what order | Curated algorithm | Optional smart boost (reorder only) | Curated algorithm alone |
| Unified input box matches | Curated algorithm | None | Same |
| Input box intent preview | AFM3, then user confirmation | Classifies intent and target | Intent preview section is omitted |
| Where an entry opens | Default per entry type, then remembered location | None | Same |

Rules:

- **Signals first, model second.** Deterministic signals produce the candidates; the model reorders and explains them. It never invents an entry that doesn't exist.
- **Never wait for the model.** Clicking, opening, searching and typing never wait on inference. A late result never moves something the user already acted on.
- **Same action, same result.** Clicks, drags and swipes never involve the model. Ranking changes with new context, never from model randomness (greedy decoding, cached decisions).
- **Confirm before acting.** The intent preview shows its interpretation ("Run in terminal", "Send to Fix parser") inside the input box's popover sheet and does nothing until the user confirms. A prefix (`$`, `/`) can force the intent.
- **Bounded context.** The model gets a compact, structured summary of workspace state, never whole files.
- **Testable.** Decisions sit behind a protocol in `EditorCore`, with the Foundation Models implementation, the curated algorithm and a fixture model that replays recorded outputs. `swift test` covers the algorithm and the fixtures. Live model quality is checked by hand against a short scenario list.

## Interaction

- Two-finger swipes on sidebar entries, title bars and the popup backdrop follow the rules in §2. Swipes inside a view body navigate back and forward. Motion follows the fingers and can be cancelled midway.
- Gestures respect the system's settings and Reduce Motion.
- Every gesture also has a mouse, keyboard and menu equivalent.
- Shortcuts follow Mac and Xcode conventions.
- Row actions appear on hover, in context menus and from keyboard focus, not as permanent buttons.

## AI model

Two kinds of AI, kept apart:

- **Interface intelligence**: AFM3 on the device. It powers the unified input box's intent preview and can boost sidebar ranking. It never edits files, runs commands or answers approvals; anything it proposes runs only after the user confirms.
- **Coding agents**: installed CLIs (Claude Code, Codex) that do the work.

Agent concepts (**Proposed**):

- **Providers**: installed agent CLIs.
- **Profiles**: named presets of provider, model, autonomy and instructions, stored as data the user can edit.
- **Chats**: agent conversations, managed like an inbox (running, needs you, ready for review, done). Active chats are persistent entries; finished ones become past chats.
- **Runs**: one agent turn each. Each run produces a **change set** that can be reviewed and reverted without Git.

- **Different tools for different tasks.** The user can pick a profile on any message. Contextual actions ("fix this error", "review these changes", "ask about this selection", "draft a commit message") start a chat with the right profile and context already attached. The user sees and edits them before Send.
- **Fewer manual steps.** Context is attached automatically and shown, so the user removes what they don't want instead of collecting what they need. Follow-ups can be queued, reviews are offered when a run finishes, and the user is notified instead of having to watch.

## Human in the loop

On by default; the human can choose to turn it off.

- **Default.** Agents ask before consequential actions. Their edits are reviewed before a chat is considered done. Git and remote actions (commit, push, PR) are the human's. Provider permission settings are respected.
- **Relaxing.** The user can grant more autonomy, up to fully autonomous runs, at whatever scope they choose (chat, profile, workspace, global).
- **Fixed rules, whatever the setting.**
  - Only an explicit human choice relaxes a safeguard. Pre, the on-device model, an agent or a repo's configuration never does it on their own.
  - The on-device model may rank an approval request higher, but never answers it.
  - The current autonomy level is always visible.
  - Stopping is always one step away.
  - Agent changes can always be reverted (within the limits in "Design review around overlapping edits").

## Built to change

- The UI shows what each provider says it can do, rather than assuming a fixed feature set.
- Unknown agent output still appears in a generic form, so new features are usable before they get a dedicated design.
- Smart entry kinds, persistent entries and content types are extensible lists, not a hard-wired layout.
- The interface-intelligence protocol can take a better on-device model later without changing the UI.
- Pre doesn't duplicate configuration the providers own (models, tools, rules). Where a provider already offers a feature, Pre shows it rather than rebuilding it.
- A shared agent protocol (such as ACP) is a possible route to supporting many agents later.

## References

- **Finder (macOS 27)**: the rounded-rectangle sidebar item shape.
- **VS Code**: drag-to-split drop zones; an agent sessions list.
- **Cursor**: a per-message model picker and agents as work items.
- **Zed**: a quiet, keyboard-first UI, multi-file review and external agents via ACP.
- **Arc**: one sidebar with pinned and transient items, and Peek as a popup.
- **Mail**: swipe actions on list rows.
- **Safari**: swipe navigation.
- **Spotlight and Raycast**: one box to search, create and run.

Common things to avoid: dense status bars, panels nested inside panels, non-native chrome, an editor that becomes secondary to chat, and a layout that rearranges itself without being asked.

## Open questions

1. **Model facts and size.** 3B or 20B; which macOS release and Macs ship AFM3; API, context size and latency. This sets the deployment target.
2. **Status bar and the rest of the title bar.** Deferred by the human. The title bar holds the unified input box, which shows the window title while idle (2026-11-22).
3. **Opening.** The default first-open location for each entry type, what a click does when the entry is already open (focus it?), and what happens when the remembered location no longer exists.
4. **Closing live work.** What the confirmation offers for each kind (for an unsaved file: save, discard, cancel; for a running build: stop or keep running in the background?).
5. **Sidebar order.** Whether a divider separates persistent and non-persistent entries, how many non-persistent entries show, and whether entries can be pinned or reordered by hand.
6. **Worktrees.** Whether opening one switches this window or opens another, where an agent's isolated result lives and how it comes back (see Review of version 1), and what happens to uncommitted edits.
7. **Unified input popover, intent preview and Just type.** How the popover sheet lays out deterministic matches alongside the intent preview, how confirmation works, and how it picks a target chat. Whether typing in the sidebar goes to the box (replacing the list's type-select) or stays with the list.
8. **Menu bar.** Which menu holds the persistent entries and how hidden ones are marked.
9. **Narrow windows.** How splits give way in a half-width or tiled window, and whether remembered locations fall back when space runs out.
10. **Terminal archive** details; default autonomy and built-in profiles; parallel-agent isolation; terminal scope (PLAN.md step 13).

## Review of version 1

The design is simpler than both earlier drafts. One concept (the smart entry) covers everything in the sidebar, and one input box in the title bar handles both instant deterministic lookup and AFM3-interpreted intent (the intent preview) inside its popover sheet. That draws a clean line around the model: it never decides where anything opens, deterministic results never wait on it, and nothing it proposes runs without the user's confirmation.

- **Closing from the sidebar.** Live work asks first, and a right swipe undoes it without risk of hitting a neighbor.
- **Remembered location by drag is learnable.** It replaces the old modifier-click open modes, which were invisible. Show the drop-zone preview while dragging, and show where a click will open on hover or in the context menu.
- **Swipe right versus click.** Two ways to open (view and popup) are easy to explain. Make sure a mouse user gets the popup through the context menu or a modifier.
- **One input, two layers.** Merging the intent preview into the unified input box's popover sheet removes the choice between two places to type. Deterministic matches appear immediately while AFM3 intent preview resolves in the same popover behind a confirmation.
- **The model is now optional nearly everywhere.** That makes the 3B variant attractive: it widens the hardware range, and only the intent preview depends on intent quality. Measure its misreads on a scenario list with both sizes before choosing.
- **A mixed list must stay calm.** A stable top block makes the list learnable; the prototype decides whether a divider is also needed.
- **Fixed rules as the floor.** Design and test every surface with the model off first. A model regression then can't break the editor.

### Make delegation predictable

- Let a first-time user send a selection with an installed provider before asking them to create a profile. Remember their choice per workspace. Show the file and selected lines beside the draft as removable attachments. On a provider switch, preview exactly which transcript excerpt and attachments the next provider will receive.
- Start with one supervised preset. Before Send, describe its effective permissions in ordinary language, including whether edits can happen immediately and which actions can prompt. Base that description on capabilities verified for the installed provider. If the provider cannot enforce a requested restriction, explain that before launch and let the user choose how to proceed.
- Show separate answers to "Is it running?" and "Have I reviewed its edits?" A stopped or failed run can still have changes worth reviewing. Keep its transcript, changed files and last reported action reachable together after Stop.

### Design review around overlapping edits

- Distinguish a run's review from the workspace's Git changes. For example, if a developer had already edited a file before sending a prompt, the run review should start at the pre-run version. Git Changes should still show everything available to stage. Label a change "observed during this run" when its author is uncertain.
- Narrow the promise that agent changes can always be reverted. Preserve recoverable file versions and make a clean revert one action. If the developer edits the same lines afterward, show the pre-run, post-run and current versions and let them resolve the overlap without losing later work. Spell out which effects file recovery covers.
- Begin with one writing run per workspace and queue a second one with a visible reason. Revisit isolated parallel runs when users need two independent changes underway. Any worktree design should explain where the result lives and how the developer brings it back, including what happens to pre-existing uncommitted edits.

### Test the layout before settling it

- Run the same short workflow in a wide window and a half-width window, with the model on and off. Select a function, ask for an edit, keep typing elsewhere, answer an approval, review two changed files, run a build and jump to its first error. Check whether the user can tell which chat needs them, predict where each click will open, get back to their editing position, and explain exactly what they are about to commit. Change whichever surface causes the first confusion.
- Count how often the user drags an entry to a new location, swipes away an entry and then searches for it again, and digs past the non-persistent entries. Those numbers show whether the curated order and remembered locations are helping.
