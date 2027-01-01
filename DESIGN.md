# Pre design

This is a high-level design reference for Pre. It covers direction, structure and principles. Earlier layouts and version 1 review notes are archived in `docs/archive/DESIGN-history.md`.

## Premise

In agentic work, a developer spends less time typing and more time **directing** tools, **supervising** their progress, **reviewing** what changed and **integrating** it (build, commit). Pre is organized around the questions the user keeps asking:

- Is anything happening, and does anything need me?
- What changed, and who changed it?
- What does the code say?
- What should happen next, and which tool should do it?

Everything the user can look at is a smart entry in one sidebar. A deterministic curated algorithm decides what shows up and in what order. An on-device model helps with bounded interface decisions only: interpreting free-form intent in the unified input box's popover sheet (its intent preview), answering short questions about Pre there from Pre Help, turning a question into a proposed search in find in files, suggesting chat context, drafting commit messages and pull requests, and naming chats and past terminals.

**Native macOS conventions.** When a new UI element has a familiar macOS counterpart, use it as the starting point for placement, appearance, and interaction. For example, the explorer follows Finder by showing the current view’s icon in a toolbar menu and marking the selected view in that menu.

**Pane toolbars and inline controls.** Use monochrome symbols in the system secondary label color for pane and popup actions, with neutral rounded-rectangle fills on hover and press. Disabled actions use the system disabled appearance, menu selections use the native checkmark, and keyboard focus uses the system focus indicator. Choose a switcher by where it sits. In pane headers (file view modes, Settings and Tasks scope), use the shared custom capsule: compact, beside flat icon buttons. In pane and settings content, use native pickers: the tabs style to switch what is shown (Plan sections, Working/Branch Changes, GitHub, History, the provider in Settings › Agents), and the segmented style to choose a value (Problems severity, New Worktree branch mode, run-revert overlap choices). Where a row can get narrow, the picker becomes a menu. The header capsule has a recessed track with a subtle hairline border and no outer shadow; the active segment renders as an elevated thumb (bright surface, hairline border, faint shadow) with primary label color in both light and dark modes. Menu buttons in headers and bars may also use this elevated active surface while their menu is open. Inline search option toggles (case, whole-word, regex, symbols in the editor find bar and Find in Files) sit as standalone compact rounded-rectangle toggles without an outer capsule track, using an accent-tinted fill and hairline accent border when active; match navigation buttons use flat rounded-rectangle icon buttons.

**Result lists.** Prioritize modern native controls and follow the existing Find result rows when building or updating result lists. Problems uses compact grouped rows, secondary location text, severity symbols and rounded hover feedback. New task diagnostics surface Problems as a dynamic sidebar entry without taking focus.

## Target architecture for Mac and iPad

**Use the current Mac Pre workspace as the iPad UX reference.** Keep the same layout, visual hierarchy, labels, commands, defaults and placement rules for supported features. Share SwiftUI components and behavior. Adapt controls where touch targets, available space, keyboard handling or system services such as Files require it. Check each feature side by side on both clients before calling it complete.

Every workspace is a local folder on Mac or iPad. Files, drafts, search, settings, plans, chat history and Git belong to that client. Ordinary folders work without Git. To start from a repository on an execution host, copy it locally once; the copy isn't linked to the original. Pre does not browse or edit a remote filesystem over SSH.

Mac can run tools locally. Both clients can send a branch’s commits over SSH to Pre Server on macOS or Linux for a build, terminal or subscription CLI agent. Approve this once per project and host, together with the folder its worktrees go in. Show the destination and explain that all history reachable from HEAD is sent, including deleted files and secrets. Block outgoing history containing `.pre` files. Uncommitted and unsaved edits stay on the device until the person moves them: before a run that would miss them, offer to move them there, where they stay uncommitted, or to run the last commit. A move never writes over the host’s own version, and files leave the device only once the host has all of them. Preserve local branches, index and remotes. Shared execution services handle both targets. Only execution services and their protocol need Linux support.

SSH carries requests over standard input and output to a bridge on the host. A private per-user Unix socket connects it to the persistent server. Each client carries the server builds for the supported host platforms and installs the matching one, verified, once per account, outside any project. Jobs survive disconnection. Reattach by run identity, recover missed events and reconcile uncertain actions before retrying. Incompatible upgrades wait for active work. Authorize each MCP request within its session. Sharing diagnostics grants no permission to run tasks or read other editor content.

Each workspace remembers where its tasks, terminals and new chats run, per device, chosen under **Run on** in the location button’s menu: This Mac or an execution host (hosts only on iPad). There is no app-wide choice; Settings › Hosts only sets hosts up. Connect when a workspace needs its host. A run can override the choice. Never silently switch hosts: when a chosen host is removed, nothing runs until the person chooses again. Local runs use the workspace’s folder. Local Mac chats can also start in an ordinary Git worktree on its own branch, which Pre never cleans up automatically.

**One checkout per workspace.** The project’s original folder is its first workspace. Additional workspaces use linked Git worktrees with distinct branches. Each keeps its layout and open panes on the device. Sidebar activity spans the project and opens in its owning workspace. Empty panes offer local activity. Each has an icon and a color. With several, a strip at the top of the sidebar, modeled on Mail’s categories, switches by tap or by swiping across it. Only the strip takes that swipe, since rows and panes have their own. As in Mail, only the strip moves with the finger. Once the workspace changes, the rows below it change in place: the ones both workspaces have stay still and the others fade, as the main area does. Switching workspaces leaves all checkouts alone. Switching branches keeps the checkout and layout, or activates the workspace already holding the requested branch.

**Host checkouts.** Tasks, terminals and ordinary chats share the workspace’s persistent checkout on each host. Pre remembers the worktree identity and last confirmed branch, and checks both before changing the host checkout. A checkout belongs to one workspace. One already on the branch is used, and a workspace whose own was deleted or moved on gets another. Worktrees go in the project’s folder on the host (`<location>/<project>/<branch>` by default), which the person sees and can change before anything is sent. The host keeps the location and each project’s folder, so every device sees the same. A device’s first run offers a project already there with the same first commit, and the person decides whether to share it; Pre never joins two on its own. Never create a location nobody approved or take over a folder Pre didn’t make.

- **Commits move by themselves, files only when asked.** Before each task, message or terminal, Pre compares both sides’ commits with Git’s own ancestry and fast-forwards the side that is behind. Saved relations are never trusted. When both have new commits, or something is in the way, the person decides before anything runs.
- **Uncommitted edits on a host stay put.** Pre never updates a worktree under them, or under running work, without asking. They are listed in Changes and committed there, with the host’s hooks, unsigned, and the commit then comes to the local branch.
- **One place for Git.** With a host chosen under Run on, committing, amending, undoing, cherry-picking, reverting, merging and deleting a branch happen in its worktree there, and this device’s branch follows. Pulled commits go there right away. Changes has one commit box, for that place. With This Mac, or no host on iPad, Git happens only here. Files changed on this device can be moved to the host or discarded, never committed here. A pull that stops with conflicts here is finished here. An unreachable host stops the action, which never falls back to this device. Before a merge leaves uncommitted files on the host behind, ask.
- **Conflicts are resolved on the host**, by hand or with a chat whose prompt the person sends, and the result comes back as a fast-forward.
- **Git decides, records only add.** `git worktree list` says which folder holds a branch. A missing or unreadable record of Pre’s is named and changes nothing, and never strands a branch’s commits.
- **Nothing is deleted by itself.** Deleting a branch asks once for this device and the chosen host together, and separately for any other host, and **Manage Host Worktrees…** lists all of them, with their sizes, to clean or delete. Another device may still use a worktree, so Pre doesn’t clean up in the background. Deleting asks before losing work. Each worktree has its own identity, so work recorded for a deleted one never runs in its replacement.

A chat stays on the host where its first message ran, and never moves when that host is gone. Its next turn follows the workspace’s branch, with a notice when that changed. One opened for a particular branch, such as to resolve a conflict, stays on it. Its agent uses the host’s installed CLI and credentials. While an agent that may edit without asking replies, updates to the worktree wait, and other editing chats on that branch queue. Replies outlive the client; only an approval the host still waits for can be answered. Give worktrees and runs separate identities so closing one run leaves the others intact. Protect active and unreviewed work from cleanup.

One execution engine runs in process on Mac and inside Pre Server. Share run identity, output, cancellation and recovery. Keep terminal input, task diagnostics and agent approvals specific to each tool. Add package targets only for concrete build or reuse needs. Local workspace operations need no remote filesystem. Commits and moved files go between a device and a host through the Git transfer.

Use one change set for review. Direct edits are already applied. Uncommitted edits on a host are reviewed and committed in that branch’s worktree, and come here only as commits. Files moved from a device join them. Read a file’s diff there when it’s opened. Keep each agent turn’s before and after snapshots immutable so later edits stay separate from what the turn changed.

Share SwiftUI views, pane rules and gesture actions where interactions match. Keep layouts and unsaved drafts per device. Use TextKit 2 with native Mac and iPad text views after verifying editing behavior and performance on both platforms. Keep input and rendering differences in small platform-specific components.

## Planning, project management and review

Pre should help a developer decide what to build, keep track of the project across sessions, and judge whether the work achieved its goal.

- **AI-assisted planning.** Bring a goal to a coding agent and work out a plan together. The agent can surface open questions, suggest an order of work and propose how to tell when a step is done. The developer can revise the plan before choosing a step to delegate.
- **Project management.** When returning to a project, the developer should be able to see the agreed goal, current priority, blocked work and next decision without reconstructing them from chat history. When priorities change, unfinished work stays visible.
- **Review.** Carry the intended outcome into the review. Use the diff and verification result to decide whether the step is complete, needs another pass, or changes what the project should do next.

### Reviewing an agent’s work

When an agent changes code, the developer should be able to follow one question through the workspace. From “What did I ask for?” in the chat, open the run’s diff, inspect the relevant code, and see the result of a build run to check that work. The developer should have enough context to accept the change, ask for a revision, or keep investigating. A run can finish while that decision is still pending.

- **Keep the developer’s place.** After inspecting a diff or build failure, the developer can return to the file and passage they were editing, even if the agent has since touched a dozen files and the sidebar has reordered.
- **Make the first session work with clicks and the unified input.** Opening work, reviewing it and returning to the editor should be discoverable on first use. Gestures, Just type and the intent preview can speed up a familiar workflow.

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

The interface model is Apple's on-device Foundation Model, version 3 (AFM3), used locally through the Foundation Models framework. No workspace content leaves the Mac for these decisions. Coding agents (Claude Code, Codex, Antigravity) are separate and keep their own providers.

- **Where it is used.** Bounded local interface decisions only: the unified input box's **intent preview** and **Ask about Pre** answers in its popover sheet (always confirmed by the user before anything happens), **find in files** (proposing a search from a natural-language question), **chat context** suggestions, **commit message** and **pull request** drafts (PR drafts can also be delegated to an installed coding agent CLI), and **chat** and **past terminal** titles. Deterministic sidebar ranking, search, and command matching in the unified input box never wait on it.
- **Model variant.** The system picks the AFM3 variant; Pre doesn't choose a size. The deployment targets are macOS 27 and iPadOS 27.
- **Model unavailable.** The model can be off even on a supported Mac (Apple Intelligence disabled, region or language unsupported, still downloading, low power). Ranking then uses the curated algorithm alone, and the **intent preview is omitted** from the input box's popover sheet (with a short note when the query doesn't match deterministic results) until the model is back. Editing is never blocked.

## Window layout

Two parts fill the window: one **sidebar** on the left and the **main area** for the rest. There are no tabs and no sidebar pages.

The main area's title bar holds the unified input box in the center, so it stays in view when the sidebar is collapsed. Like VS Code's command center, the idle box shows the window title, so the title isn't repeated beside it. Clicking outside it ends editing and keeps the text; Esc clears it. Beside the box, the title bar shows window-wide orientation (**Branch & Worktree** and **Changes** in Git workspaces, with **Changes** showing a count when uncommitted changes exist) and on-demand ambient status that disappears when idle (**Pull Request & Checks**, **Live Activity** for running or attention-needing chats and builds, and **Problems**). Optional action and layout buttons (**Run Task**, **New Chat**, **New Terminal**, **Layout Menu**, **Split Right**, **Split Below**, **New Popup**) are off by default. Every title bar item (including **Sidebar Toggle**) can be shown or hidden in **Customize Toolbar…** (right-click the title bar), a sheet with a switch per item where dragging reorders the items on each side of the box; Sidebar Toggle keeps its place. Pane headers have the same sheet, **Customize Header…**. The iPad toolbar uses the same controls, settings and sheet, opened only from **⋯ › Customize Toolbar…**: touch and hold would give one button two menus, and a hidden button couldn't bring itself back. It fits controls by a fixed priority, not the chosen order, so the command bar and **⋯** always stay. Unlike on the Mac, Host is on the trailing side, as an icon sharing **⋯**'s background: on iPad the leading side says where you are, and Host is a setting. It names only the host, because work there always uses the branch checked out here. With no host chosen it reads **Choose Host** in its own background. While the sidebar is beside the main area, Branch sits at the leading edge of the sidebar's own bar, flat, above the workspaces; otherwise it is in the toolbar with Changes. The Mac keeps it in the title bar, as the traffic lights leave too little room in the sidebar's. A background is shared only by neighboring buttons of one kind (Branch with Changes; New Chat with New Terminal; the layout and split buttons); Run Task has its own, and Live Activity and Problems are flat, tappable text as on the Mac. The command bar is a standard toolbar button and its dropdown a system popover, so the glass turns from one into the other as with a system menu; the dropdown's rows sit directly on it, with no second glass layer.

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

The sidebar holds only **smart entries**: rounded rectangles, like a Finder sidebar item in macOS 27. **Anything that can open in the main area is a smart entry**: files, folders, the file explorer, changes, diffs, chats, terminals, builds, commits, worktrees and future content types. Each entry carries its own state badge (unsaved, running, needs you, change count).

Entry icons are all neutral gray, regardless of kind or the system accent color. The symbol shape identifies the kind. Color appears only for state, such as selection, focus, drop targets, badges and Git status, so a colored mark always means something needs attention or has changed.

Nothing else lives in the sidebar: no section pages, no toolbars, no input box.

### 2. Smart entry interactions

| Action | Result |
| --- | --- |
| **Click** | Opens the entry in the main area according to its group's placement setting (or focuses it if already visible). |
| **Drag into the main area** | Drop zones on the target pane: **center** replaces that pane (dropping an already-open pane onto another occupied pane swaps them); **top**, **left**, **right** or **bottom** splits it on that side. |
| **Swipe right on a sidebar entry** | If the entry is only in the sidebar, its row transforms into a popup. If it is open in a pane, that pane floats as a popup, as with a left swipe on its title bar; expanding puts it back in its place. Right swipe on an interactive Git status badge peeks the file’s diff as a popup (for both closed and open files) without changing an open file pane’s view mode. |
| **Swipe right on the popup title bar or blank area** | The popup expands smoothly into its pane, using the same placement as the Expand button and ⌘Return. |
| **Swipe left on a pane title bar** | That pane becomes a popup. Expanding it restores its place in the split if the layout still permits. |
| **Swipe left on the popup title bar or blank area** | The popup minimizes into its sidebar row. Its entry stays available there with its edits and ongoing work. |
| **Pinch in anywhere over a pane or popup** | Minimizes the pane or popup into its sidebar row in one step. |
| **Swipe left on a sidebar entry** | **Closes** the entry with a sliding animation. Its pane closes, and the entry leaves the sidebar. A persistent entry becomes hidden; a non-persistent entry is dismissed. An entry with live work asks for confirmation first (see below). |

- **Gesture targets.** The starting point determines the action. While a popup stays inside the main area (wide windows), sidebar rows and their Git status badges stay interactive (swiping right on a row peeks it as a popup; swiping left closes it), and “blank area” means anywhere outside the popup in the main area or empty sidebar space. In narrow windows where a popup spills over the sidebar, “blank area” covers the whole window outside the popup. The popup body keeps its content gestures.
- **Fixed layout & placement.** The main area uses a fixed split layout that only changes via explicit dragging or **View → Layout** commands (`Split Left/Right/Above/Below`, `Reset Split Sizes`, `Close Other Panes`, or removing an empty slot). **Utilities** (Find in Files, Settings, Help) open as a **Popup** by default (one switch, **Open Utilities as Popups**). For everything else: an entry already in a pane is focused; in a single-pane layout it replaces the pane; in a multi-pane layout it opens in a blank slot (focused first, then most recently emptied) or replaces a provisional pane (italic title) as provisional, and once every pane is permanent it opens as a **Popup** instead of evicting an occupied pane. Links and rows inside a view open in another blank or provisional slot in a multi-pane layout, or as a popup otherwise (including in a single-pane layout). A provisional pane becomes permanent when you edit a file, type in a terminal or chat composer, double-click its header, choose **Keep Pane**, or explicitly reopen/place it—not on scrolling or single-clicking to read. Closing or minimizing an occupied pane leaves its slot blank with a faint dashed border, a restore button for the previous pane, a `⋯` layout menu, a second close button to remove the slot, configurable shortcut tiles (with customizable tiles and column count, and no extra hint text or duplicate split buttons), and an **Active** list of live chats, terminals, tasks and unsaved files not currently open in another pane (hidden when none are active). Explicit drags, directional commands, and expanding a popup (`⌘Return` / swipe right) always split or replace as permanent.
- **Confirm before closing live work.** Closing from the sidebar asks first on anything running or unsaved (an unsaved file, a running terminal or build). An idle terminal closes without asking.
- **Row appearance during a swipe.** The sidebar row and the popup share one layout, so the entry reads as one object moving.
- **One place at a time.** An entry is either a pane in the main area or a popup, never both (with one read-only exception: peeking a file’s Git diff via its status badge floats a diff-only popup over an open File pane without disturbing it, and expanding that peek switches the existing pane to the diff). Its sidebar row stays visible in the same position while the entry is open as a popup or a pane.
- **Undo a sidebar close.** Closing a sidebar entry collapses its row immediately. ⌘Z undoes the latest sidebar close (when no text view holds focus).
- **Closed by swipe means "not now".** A pane closed by a left swipe is not added to recently closed panes. Closing a pane any other way is.
- **Equivalents.** Every gesture has a context-menu, keyboard and menu equivalent (Open, Open as Popup, Expand to Pane, Minimize to Sidebar, Close or Hide), per the design goals. Drag has a menu equivalent for "split to the left/right/top/bottom of the focused pane".
- **Pin, unpin, and sort.** Hovering a toggleable sidebar row's leading icon swaps it to a pin (`pin` for dynamic entries, `pin.slash` for persistent entries) inside a compact pill; clicking it toggles whether the entry is persistent or dynamic without stealing focus or changing selection (clicking the rest of the row opens normally). Any entry can be pinned or unpinned except Home when no folder is open. Context menus (`Pin`/`Unpin`), `View › Pin in Sidebar`/`Unpin from Sidebar`, and VoiceOver (`AXButton`) provide equivalents. Workspace tools are sorted by dragging in Settings › Sidebar › Pinned Entries (VoiceOver: adjust the row), not in the sidebar; open chats and terminals take the position of the Chat and Terminal rows, and pinned files can't be sorted there. In the sidebar, dragging a row only opens it in a pane or split. A file or folder dragged from Projects or a pane title and dropped in the persistent section is pinned at its end; the sidebar doesn't accept its own rows, which are pinned with the pin button. The `Go` menu and `⌘1`–`⌘9` follow the sorted order. Pin overrides and custom persistent order are saved per workspace in `.pre/main-area.json`.
- **Badge shortcuts.** A sidebar row isn’t restricted to a single click target: clicking a state badge can jump straight to that state, with hover feedback and a context-menu and accessibility equivalent. For a file with Git changes, clicking its status badge opens the file card directly to one predictable diff mode: Unstaged whenever unstaged, untracked or conflicted changes exist (including `MM`), otherwise Staged. When a file is in a non-default view mode (open or minimized/parked in the sidebar), its sidebar row shows that mode’s icon and its Git status badge becomes non-interactive while a Git view is active; minimizing a pane or replacing it with another entry preserves its current mode, while closing it (`×` / `⌘W` or closing from the sidebar) or clicking an already-focused file row resets it to the default File view (clicking a minimized or unfocused file restores or focuses it first without changing its mode). Right-swiping an interactive Git status badge (or choosing Peek Unstaged/Staged Changes from its context menu) opens a dedicated diff popup (with no view-mode picker) for both closed and open files without altering the file’s stored mode; dismissing leaves the file unchanged, and expanding promotes that diff into a pane.

### 3. Persistent smart entries

Always available by default, and always listed at the top of the sidebar. Including, but not limited to:

- **Folders**: the window's **main folder**, named after the folder, then one entry per **reference folder**. Click one to open its file explorer.
- **Changes**: the workspace's Git changes.
- **Worktrees**: the Git worktrees of the main folder's repository, so separate lines of work (a branch, an isolated agent run) are listed in one place. Appears automatically as a persistent entry once the repository has at least one linked worktree (`count > 1`); in single-checkout repos it stays out of the sidebar by default (reachable from the title bar's Branch & Worktree menu, Workspace › Git › Worktrees, or `⌘L`, and pinnable once opened). Opening a worktree opens its own window with the worktree as main folder.
- **Active chats**: agent conversations in progress.
- **Terminal sessions**: running terminals. While none runs, a persistent **Terminal** entry stands in their place (like Home without a folder); opening it starts a shell in the main folder, whose entry replaces it.
- **Configured tasks and running builds**: workspace tasks defined in `.pre/tasks.json` (builds, tests, scripts) appear as persistent entries by default (clicking opens a ready-to-run view; a trailing quick action runs or stops in place, reusing the entry while running or finished). When `.pre/tasks.json` is absent or has no tasks, a persistent **Configure Task** entry takes their place and opens the GUI `tasks.json` editor (with direct raw JSON editing). Pre also detects tasks from common build files at the top of the main folder (Swift packages, `package.json` scripts, Cargo, Go, Make and CMake) using tools already installed on the Mac; it bundles no toolchain. Detected tasks run from the unified input, Workspace › Tasks in the menu bar and the Run Task button, need the same first-run trust as workspace tasks, and can be added to `.pre/tasks.json` to customize them. Ad-hoc runs (global tasks or concurrent runs) also appear as persistent running-build entries until closed.

Rules:

- **One main folder, any number of references.** A window has one main folder, the first one opened. It owns Git, `.pre/` (layouts, tasks), and the default folder for terminals, builds and agents. Reference folders are for reading and editing code next to it. They have no Git or tasks of their own, agents can be given them as extra folders, and the list is saved in the main folder's `.pre/`. Open Workspace Folder… opens the folder as a main folder or brings its workspace window forward. Add Reference Folder adds to the current workspace. A left swipe on a reference removes it from the window, not from disk.
- **`.pre/` is personal.** It holds machine-specific state (absolute paths, layouts, tasks), so it is hidden in the file explorer and kept out of Git by default (a setting turns this off). Shared, committed configuration is a later decision.
- **Home.** With no folder open, the folders' place is taken by **Home**: open a folder, or pick a recent one. Once a folder is open, Home is no longer pinned but stays reachable from the menu bar and the unified input box.
- **Hide with a left swipe.** Any built-in persistent entry can be hidden. One the user pinned shows Unpin instead. Settings › Sidebar › Pinned Entries lists the workspace's tools, whether or not they are open or pinned, but not individual files and sessions. Turning off a default entry hides it; turning off an optional tool unpins it; the switch never closes or stops anything. Each changed entry has its own **Reset**. Opening a hidden entry shows it again. **Restore Default Entries** is there too, not in the menus.
- **Always in the menu bar.** Every persistent entry (including user-pinned entries) and every built-in persistent entry (even if unpinned or hidden) stays reachable from the menu bar, so the menu is a stable map of the app.
- **One list, persistent entries first.** Persistent entries keep a stable order at the top, separated by a divider from the non-persistent entries below that reorder with activity.

### 4. Non-persistent smart entries

Entries that come and go with activity, listed below the persistent entries. Including, but not limited to:

- **Recently closed panes** (not those closed by a left swipe).
- **Recently edited or changed files** (by the user or an agent).
- **Past chats.**
- **Git commits.**

**Dynamic ordering settings.** Settings › Sidebar defaults to Groups by Recent Activity. New diagnostics promote Problems, followed by the associated build when it is dynamic. Entries by Recent Activity ranks each visible row individually. Custom Group Order uses an editable sequence independent of persistent rows. Terminal History is a separate group and archiving a terminal adds no activity. Activity is local to the open window. All three modes default to eight recent files, three recent folders, one past terminal, three recent commits and three past chats below the divider; terminals, commits and chats keep the newest. Global and workspace visibility settings accept zero through the retention maximum, or Unlimited. Pinned rows have their own section, and the unified input searches the full retained history. Other dynamic groups have no sidebar limit.

**History.** Go › History (⌘Y) opens one History entry, a pane by default (under Navigation), with **Chats** and **Terminals** tabs and a filter. It lists everything retained, while the sidebar shows only the newest few of each group (commits live in Changes). It is one entry with tabs rather than one pane per kind, so the sidebar stays short. Opening an item follows the link rule: it opens as a popup (stacking if History is itself a popup, or focusing the pane if already open), with ⌥-click for a pane and ⌘-click for a split.

**Ordering.** Whether an entry turns up, and in what order, is decided by a **curated algorithm**: deterministic, explainable signals such as recency, frequency, Git status, agent activity and errors in output. Sidebar ranking and row limits are independent of AFM3.

- **Rows don't move under the user.** Reordering waits until the pointer and keyboard are outside the sidebar, and is animated (a crossfade with Reduce Motion).
- **Why is this here?** (Proposed) Each non-persistent entry can show a one-line reason ("edited by Fix parser 2 min ago").

### 5. Unified input box

The single place to type commands, searches and free-form intent, centered in the main area's title bar and focused by Just type, with ⌘L (the browser address-bar shortcut) as the one fallback; ⌘K is not an input-box shortcut, and in a terminal it clears the screen as in Terminal (the habit should be Just type). A bare line number such as `42` or `42:7` ranks Go to Line first while a file is open, so ⌘L, a number and Return goes to that line as in Xcode. The box stays in view when the sidebar collapses. On focus or typing, AppKit presents the results in a rounded menu panel centered beneath the field, with compact two-line rows and an accent-colored selection. Both use a fixed 480-point content width, reduced when needed to fit a narrow main area. Filtering changes the height.

- **Instant deterministic results (no model).** Searches smart entries (including hidden persistent entries and anything not currently shown), creates smart entries (new file, chat or terminal), and executes commands, ordered by a curated algorithm. Because AFM3 is not in the loop for these matches, results are instant and predictable.
- **Just type.** Typing while no text input has focus focuses the box and keeps what was typed, so lookup never needs ⌘L first. Keys a focused pane handles itself (the editor, a terminal, a pane's own shortcuts) never reach it; lists (sidebar, explorer) give up type-to-select so typed text reaches it, and Esc returns focus to where it was.
- **Intent preview (AFM3).** For free-form text, AFM3 interprets the intent (chat message, terminal command, commit message, app action), displays its proposed interpretation and target directly in the popover sheet, and acts only after the user confirms. A prefix (`$`, `/`) can force the intent without waiting on the model.
- **Model unavailable.** When AFM3 is unavailable, the deterministic results work unchanged and the intent preview section in the popover sheet is omitted (with a brief explanation if no deterministic result matches).

### 6. Main area

Everything that can be looked at: code editor, diff, chat, terminal, file explorer, Changes, and future content types.

**Terminology.** Each tile of the main area is a **pane**, which shows one smart entry; a **popup** floats the entry over the panes instead; a **split** divides panes. Use these words in UI text, help, docs and code (`MainAreaLayout.PaneID`, `focusedPane`, Close Pane). Reserve "view" for SwiftUI and AppKit views, the View menu and view modes (File, Unstaged, Staged).

When adding a new way to view a file, prefer adding a segment to the existing file pane. Unstaged changes, Staged changes, Conflicts, and Preview follow this pattern. A compact, symbol-only segmented capsule on the trailing side of the pane header offers File and the available Unstaged, Staged, Conflicts, and Preview modes using the shared recessed track and elevated active thumb (see Pane toolbars and inline controls). Each segment has a tooltip and an accessibility label. Opening a Changes row selects the corresponding segment in the same file card, including in a popup. If the selected side becomes empty, keep it visible until the user leaves it. File › Compare with Last Commit opens the combined patch as a temporary Comparison segment.

**Changes, commit history, and GitHub.** The top of Changes uses native tabs to switch between **Working Changes** and read-only **Branch Changes** (the combined diff of the branch's commits against its merge base, with a base-branch picker), paired with a flat toolbar button that toggles **Commit History** (side-by-side in wide panes, stacked in narrow or tall panes, with a remembered divider position). In Working Changes, the branch/remote controls and the GitHub pull request row sit together in one header without a divider between them. When the branch's remote is on GitHub and `gh` is available, Changes surfaces the branch's pull request, checks (with failed GitHub Actions logs viewable in-app and handoff to chat), PR creation (drafted by AFM3 or an optional agent CLI), and a comment-count badge that opens the on-demand **GitHub** pane. The **GitHub** smart entry (on-demand under Source Control, reachable from Workspace › Git › GitHub, `⌘L`, the PR comment badge in Changes, or the title bar PR popover, and pinnable once opened) uses native tabs to show **Current PR** (summary, checks, general conversation comments, review summaries, and inline review threads), **PRs** (open repository pull requests), and **Issues** (open repository issues with Start Chat / Add to Chat). Open files also show inline review comments via gutter markers and a header popover button with Add to Chat. Local Git and editing work unchanged without `gh`.

**Committing.** One commit button whose title and caption always say what it will do: what goes in, and what is left out. A scope menu defaults to Automatic: staged changes if any, otherwise every tracked change. Amend reuses the last message and warns when that commit is already pushed. Less common options (sign off, skip hooks) sit in a menu, and a commit made in Pre can be undone at once, keeping its changes staged.

**Settings.** Settings is a dynamic smart entry opened inside the workspace window as a popup by default via `⌘,` (`Pre › Settings…`, opening a Home window with the Settings popup when no window is open), and can be expanded into a pane, minimized to the sidebar, or pinned. Keeping Settings inside the window lets a growing two-column searchable form (with a compact header capsule for `Global | Workspace` matching the file view-mode chooser plus standalone `Open JSON` and `Reveal in Finder` header buttons, category list and filter on the left, and grouped controls on the right) sit directly over or beside live code, and lets a plain-language request in the command bar open and highlight the matching setting. The person always changes the value. Mac and iPad share the layout; each app shows only the categories it supports, and iPad edits global settings only.

**Pre Help.** The Help menu opens a workspace popup that can expand into a pane. Each window keeps its selected Markdown topic and filter. Wide panes have a topic column; narrow panes use a topic menu. Unified input searches topic titles, headings and article text. Confirming a Help intent opens the selected topic in the same window.

- **Panes and splits.** Panes tile the main area. Dragging an entry onto a pane's drop zones replaces or splits it (see Smart entry interactions).
- **Popups** share a container with the tiled panes and float above them as a stack. The same card moves between its popup frame and pane frame. Opening another popup while one is open stacks the new popup in front of it, scaling earlier popups down and stepping them upward behind it (reopening an entry already in the stack pops back to it). Dismissing pops the top popup (returning a stacked popup's entry to the pane it left if the layout hasn't changed); clicking a peeking card behind it jumps back to that card; expanding turns the top popup into a pane and dismisses the rest of the stack.
- **Pane headers and history.** Each pane and popup has a small header naming the entry and its state; each pane keeps its own Back and Forward history for two-finger swipe inside the body and optional header buttons (hidden by default on the Mac, shown on iPad, which has no swipe; popups use the popup stack instead). Right-clicking a pane or popup header shows or hides individual header controls; Close always remains visible and hidden actions stay reachable from menus and shortcuts. A chat’s header names where the chat runs, tinted when new work runs elsewhere; the message field doesn’t repeat it, and shows only why a chat can’t go on.
- **Pane focus.** The active pane shows a consistent accent-colored border across all pane kinds (including empty pane slots). Clicking a pane focuses it; pressing Escape (or clicking blank space in the sidebar, main canvas, or title bar) clears pane focus without changing the layout.

### Terminal lifetime

Running terminals appear as terminal-session entries. A shell the user ends leaves the sidebar; a command that ends on its own (a build, a test run) stays marked Exited with its exit code, output and Rerun until closed. Closed terminals appear as dynamic sidebar entries. Search the unified input by command, title, folder or output. Opening history shows selectable output and New Terminal Here starts a fresh shell in the recorded folder. The workspace keeps the latest 20 closed terminals by default, with up to 64 KiB of plain text each. Settings › Environment controls retention. Agents' own commands belong to their chat's transcript. Show Terminal (⌘J, also ⌃`) brings up the last-used terminal, or a new one, and pressed in a terminal goes back to where it came from.

## Intelligence

| Decision | How it is made | Model role | Without the model |
| --- | --- | --- | --- |
| Non-persistent entries: which turn up, in what order | Curated algorithm | None | Curated algorithm alone |
| Unified input box matches | Curated algorithm | None | Same |
| Input box intent preview | AFM3, then user confirmation | Classifies intent and target | Intent preview section is omitted |
| Input box answer about Pre | Curated pick of one Pre Help section | Answers from that section only, or declines | Help topics still match by name |
| Find in files | Plain search, run by the user | Proposes a search from a question (user edits and runs it) | Plain search only |
| Where an entry opens | Fixed layout and per-group setting (Pane or Popup) | None | Same |

Rules:

- **Signals first, model second.** Deterministic signals produce the candidates; the model reorders and explains them. It never invents an entry that doesn't exist.
- **Never wait for the model.** Clicking, opening, searching and typing never wait on inference. A late result never moves something the user already acted on.
- **Same action, same result.** Clicks, drags and swipes never involve the model. Ranking changes with new context, never from model randomness (greedy decoding, cached decisions).
- **Confirm before acting.** The intent preview shows its interpretation ("Run in terminal", "Send to Fix parser") inside the input box's popover sheet and does nothing until the user confirms. A prefix (`$`, `/`) can force the intent.
- **Bounded context.** The model gets a compact, structured summary of workspace state, never whole files.
- **Testable.** Decisions sit behind a protocol in `EditorCore`, with the Foundation Models implementation, the curated algorithm and a fixture model that replays recorded outputs. `scripts/test.sh` covers the algorithm and the fixtures. Live model quality is checked by hand against a short scenario list.

## Interaction

- Two-finger swipes on sidebar entries, title bars and the popup backdrop follow the rules in §2. Swipes inside a pane body navigate back and forward. Pinching in over a pane or popup minimizes it to the sidebar (§2), so pinch never zooms content. Left-swiping a sidebar entry to close or reveal actions follows the fingers and can be cancelled midway. Popup/pane swipes (opening, expanding, floating or dismissing a popup) and pinches instead fire one action once they cross their threshold and play the full animation. On iPad a pinch shrinks the card as it goes and minimizes when it ends; spreading back out before letting go cancels it.
- Gestures respect the system's settings and Reduce Motion.
- Prefer Core Animation for transitions that zoom in on UI, such as a sidebar row growing into a pane. When practical, lay out the content at its final size and animate the layer transform so text and controls don’t reflow during the zoom.
- Every gesture also has a mouse, keyboard and menu equivalent.
- Shortcuts follow Mac and Xcode conventions.
- Row actions appear on hover, in context menus and from keyboard focus, not as permanent buttons.

### Keyboard shortcuts

Settings › Keyboard edits the global `commands.keybindings` list. For example, `{"key":"cmd+j","command":"toggleComment","when":"editor"}` adds ⌘J in text editors. A leading minus on the command removes a binding. Omitting the key on a removal clears that command’s bindings.

Pre resolves a key against the focused control (editor, terminal, input box or sidebar), then the focused pane (explorer, Find, Changes or Settings), then global bindings. Within a scope, a user binding overrides a built-in one. Two user bindings on the same key in that scope conflict. The menu shows the first effective binding in the most specific applicable scope. Shortcuts use one keystroke so standard menus can display and dispatch them.

A focused terminal receives typing and unassigned Control keys. Pre handles its active command shortcuts, including ⌘K to clear the screen. Option uses the keyboard layout by default. Enabling **Use Option as Meta in Terminals** sends Meta input to the terminal, including existing sessions.

## AI model

Two kinds of AI, kept apart:

- **Interface intelligence**: AFM3 on the device. It powers the unified input box's intent preview and answers about Pre, find-in-files search plans, chat context suggestions, commit messages and PR drafts, and chat and past terminal titles. It never edits files, runs commands or answers approvals; anything it proposes runs only after the user confirms.
- **Coding agents**: installed CLIs (Claude Code, Codex, Antigravity) that do the work.

Agent concepts:

- **Providers**: installed agent CLIs.
- **Modes**: what the agent may do and how it works (Ask, Plan, Code), independent of provider, so any mode runs on any provider that can honor it. A mode sets autonomy and may suggest a model; its know-how comes from skills.
- **Models**: who answers, picked separately per chat (provider, model, effort).
- **Chats**: agent conversations, managed like an inbox (running, needs you, ready for review, done). Active chats are persistent entries; finished ones become past chats.
- **Runs**: one agent turn each. Each run produces a **change set** that can be reviewed and reverted without Git.

- **Different tools for different tasks.** The user can pick a mode on any message. Contextual actions ("fix this error", "review these changes", "ask about this selection", "draft a commit message") start a chat with the right mode and context already attached. The user sees and edits them before Send.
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
  - Agent changes can be reverted from preserved pre-run file versions; when the developer has edited the same lines afterward, Pre shows the pre-run, post-run and current versions to resolve the overlap without losing later work.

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

1. **Isolated agent runs in worktrees.** On a host, every branch has its own worktree, so isolating a run there means switching to another branch first; uncommitted edits stay behind unless they’re moved to the host first. Writing runs queue one at a time per folder (with Send Now and Cancel). Still open: whether agent runs on this Mac get one-step worktrees.
2. **Narrow windows.** How splits give way in a half-width or tiled window.
3. **Default autonomy and built-in profiles.** Parallel-agent isolation and built-in permission presets beyond the default supervised mode.
