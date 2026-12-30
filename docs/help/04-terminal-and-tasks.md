# Terminal, tasks and problems

Run interactive shells, define repeatable build or test tasks, and jump straight from compiler errors to source lines.

## Terminals

| Action | How |
| --- | --- |
| Show or hide the terminal | **Workspace → Show Terminal** (`⌘J`) |
| Open another shell | **Workspace → New Terminal** (or `⌘N` while a terminal pane is focused) |
| Clear the screen | `⌘K` (with the terminal focused) |
| Close and end the shell | Click **×** or press `⌘W` (asks first if a command is still running; moves to past terminals) |
| Hide while keeping the shell alive | Click **−** (Minimize to Sidebar) or pinch in |

In a terminal popup, **New Terminal** opens the shell in the same popup. Any previous shell stays available in the sidebar.

When a local shell moves out of the workspace folder, the pane header shows its current path after the title (relative inside the workspace, or `~`-abbreviated outside it). Hover over the title for the full path, ⌘-click the title for the folder hierarchy menu, or right-click the header for **Open Folder**, **Open Enclosing Folder**, **Enclosing Folders**, **Reveal in Finder**, and **Copy Path**.

With the on-device model on, a finished command or a closed shell gets a short title from the commands it ran. The title replaces the terminal's name in the sidebar, Past Terminals and the chat Context picker once you move focus and the pointer out of the sidebar.

### Terminals on a host

The location button in the title bar sets where this workspace’s work runs: **This Mac** or a host. With a host chosen, the sidebar’s **Terminal** entry shows its name and opens in the workspace’s [synced copy](10-execution-hosts.md#the-synced-copy) there, brought up to date with your saved files first. Its pane or popup opens right away and shows what the host is doing until the shell is ready; close the pane or dismiss the popup to cancel the launch and stop the update at its next step (a step the host has already started finishes). If the host can’t be reached, the pane says why and offers **Retry** (on the Mac, also **Open on This Mac** and **Options…**). If the folder can’t be updated, the terminal still opens and says why. Right-click **Terminal** to switch under **Run On** or choose **New Terminal with Options…**.

Choose **Workspace → New Terminal with Options…** (on iPad, **Workspace (⋯) → New Terminal…**) to override the destination for one shell and pick:

- **Run terminal on**: **This Mac**, or a host from **Settings → Hosts**. The iPad has no local shell, so it lists hosts only.
- **Folder**: the current workspace on **This Mac**, or on a host the **Synced Copy** that tasks there use too. **Host Home** opens your home folder on the host; `cd` from there to work in the host’s own files, which don’t include your local edits. You can also **Reattach** to a shell that's still running there.

**Open a file a host terminal shows**, such as `src/app.swift:12`, `/var/log/app.log` or `~/notes.txt`: ⌘-click it on Mac, or tap it on iPad. You can also right-click or touch and hold it and choose **Open**. Relative paths start from the shell's current folder, so a path printed before you used `cd` may not be found. A path with spaces needs quotes around it, as `ls` prints on Linux. Links a program makes itself, as `ls --hyperlink` does, open where they point. Pre opens your local file when it's the same, or [the host's version](05-git.md#local-and-remote-versions), read only.

On iPad, a plain name without a folder or line number, as in `ls` output, opens only from the menu. In a program that uses the mouse, such as `vim`, taps go to the program. The terminal’s touch key bar appears only when no hardware keyboard is connected.

The first time, Pre asks before sending anything to that host.

The header of a host terminal notes the host's name after the title (along with **Host folder** when the shell isn't in the synced copy, and the current remote path once you `cd` out of its starting folder). On the Mac, hover over the title for the shell's current folder and running command, or right-click the header or inside the terminal for **Copy Remote Path**. If the connection drops, a bar above the terminal says why and offers **Retry**; it goes away once you're reconnected. Saved files sync to the synced copy automatically while the host is connected (on the Mac, saving connects to the workspace's host if needed); choose **Synced Copy → Update Synced Copy** in the location button’s menu to refresh on demand.

- **The shell belongs to the host.** Closing the window, quitting Pre, sleep and a lost connection only detach. Pre reconnects and continues after the last output you saw. Nothing typed while disconnected is sent later. If the connection drops while you type, Pre says your last input may not have arrived and doesn't repeat it.
- **Long output.** The host keeps the last 2 MB for reattaching. A bar above the terminal says so when earlier output is missing.
- **Ending it.** Type `exit`, or close the terminal with **×**, `⌘W` or **Close** on its sidebar row. To keep it running, minimize it (**−**) instead. Pre asks first if a command is still running, also for a terminal you haven’t opened since launch. If the host can't be reached, you can keep the terminal listed or remove it from Pre.
- **Its files stay.** Edits made on a host are never copied into your workspace by themselves; use [Retrieve Changes](05-git.md#retrieve-changes).

A terminal uses your account on that computer. The folder is where it starts, not a limit on what it can change.

## Define a task

Choose **Workspace → Tasks → Configure Tasks** to add a task in the form editor, or **Workspace → Tasks → Edit Workspace Tasks** to edit `.pre/tasks.json` directly. Workspace tasks override global tasks with the same label.

```json
{
  "version": 1,
  "tasks": [
    { "label": "Build", "command": "swift", "args": ["build"] },
    { "label": "Check File", "command": "swiftlint", "args": ["lint", "${file}"], "cwd": "${workspaceRoot}" }
  ]
}
```

Commands start in the main folder by default. Use `cwd` to change directories, `env` to pass environment variables, and `shell: true` for shell features such as pipes or redirects. Supported variables include `${file}` (active file) and `${workspaceRoot}` (main folder).

## Detected tasks

Pre finds ready-made tasks in the main folder's build files, so you can run a build without configuring anything. Each detected task is named after the command it runs, except CMake presets with a `displayName`, which are named by it: a build preset shown as `Debug` becomes **Build Debug** (likewise **Configure** and **Test**).

| Build file | Detected tasks |
| --- | --- |
| `Package.swift` | `swift build`, `swift test` |
| `package.json` | `npm run <script>` for each script (`pnpm`, `yarn` or `bun` when their lockfile is present) |
| `Cargo.toml` | `cargo build`, `cargo test`, `cargo run` |
| `go.mod` | `go build ./...`, `go test ./...` |
| `Makefile` | `make` and `make <target>` for each target |
| `CMakePresets.json` | `cmake --preset`, `cmake --build --preset` and `ctest --preset` for each preset |
| `CMakeLists.txt` without presets | `cmake -S . -B build`, `cmake --build build`, `ctest --test-dir build` |

Pre doesn't install any of these tools; it uses the ones on your `PATH`. Detected tasks appear in **⌘L**, **Workspace → Tasks** and the **Run Task** button's menu under **Detected**. Like workspace tasks, Pre asks you to trust each one before its first run. A workspace or global task with the same label replaces the detected one.

To see a detected task, open **Workspace → Tasks → Configure Tasks** and click it under **Detected**. Pre shows its label, command and working directory read-only, with **Run** to run it as is. To change it, click **Customize**: Pre copies it into your workspace tasks, where you edit it and click **Save**. It becomes a workspace task in `.pre/tasks.json` with its own sidebar entry. With no workspace tasks yet, choose one from **Add Detected Task** to copy it straight in.

## Run and inspect

1. Press **⌘L** and type a task’s label (for example `Build`), then press **Return**. Review and trust the command if Pre asks on first run.
2. Watch streaming output in the running-build entry; click **Stop** to cancel or **Rerun** after it exits.
3. Choose **Workspace → Show Problems** (⇧⌘M) and click any reported error or warning to jump to its file and line.

After the jump, a popover beside the line shows the error or warning message; click elsewhere to dismiss it. While problems remain, their line numbers in the editor are red (errors) or orange (warnings); click one to see the message again. Clicking a `path:line` link in task output does the same.

### Trusting a task

The first time a workspace or detected task runs, Pre shows the command it will run, the host (**This Mac**) and the folder, and asks you to confirm. Your approval covers that task in this project on this host. Pre asks again when you change the task’s command, arguments, folder, environment or shell setting, or when its command now finds a different program on your `PATH`. Global tasks never ask.

### Output and problems limits

Each run keeps the newest 2 MB of its output and up to 1,000 problems. Starting a task again, or rerunning it, starts a fresh run: anything a replaced run prints afterwards is ignored, so its late output never mixes with the new run’s problems.

When a reported location ends with a colon and the message continues on indented lines below it, as in CMake warnings, Pre joins those lines into the message.

To run a task with one click, turn on **Run Task** by right-clicking the title bar. If you hid the task in the sidebar, running it from the title bar keeps it hidden, even when the output opens over a popup. It runs the selected workspace or detected task and turns into **Stop** while a task is running. Its arrow menu picks another task or opens **Configure Tasks…**, and running one of these tasks any other way also selects it; the selection is remembered per workspace. With no workspace or detected tasks, the button reads **Configure Task**.

Closing a task’s pane with **×** or **⌘W** stops the task if it is running (asking first) and clears its output and problems; the task stays in the sidebar, ready to run again.

When a task won’t run on **This Mac**, its run buttons name the host, such as **Run on nuc**. In a task popup, **Run** and **Rerun** show output in place. **Edit Task** and **Show Problems** open over the task. Press ⌘W to return.

## Choose where work runs

The location button in the title bar names where this workspace's tasks, terminals and new chats run. Click it and choose under **Run On**:

- **This Mac** runs in your folder and works without Git.
- **A host** runs in the workspace’s [synced copy](10-execution-hosts.md#the-synced-copy) there. Tasks, terminals and chats share it. See [Chat on a host](08-chats.md#chat-on-a-host).
- **A branch** listed under a host runs in that [worktree](10-execution-hosts.md#worktrees-on-a-host), apart from the synced copy.

The same menu has:

- **Retrieve Changed Files**, when the last sync found files changed on one of your hosts. Local tasks don't include those files until you retrieve them, and Pre doesn't check for newer changes until the next sync.
- **New Worktree**, which makes a worktree on the chosen host and switches to it, and **Worktrees**, to make one with a name you choose, or clean or delete the chosen host's worktrees.
- **Synced Copy**: when the chosen host's copy was last updated, **Update Synced Copy**, files that weren't sent, and moving or [removing the synced copy](10-execution-hosts.md#remove-the-synced-copy).
- **Add Host…** (when no hosts are set up yet), which adds a host and chooses it for this workspace, or **Manage Hosts…**, which opens **Settings → Hosts**.

The button marks where work runs, not whether the host is reachable right now, adds a small ↑ to its icon when a sync takes more than a moment, and shows an orange dot when sync is paused on a host (even while you're on **This Mac**). Hover over it to see the current step, which **Synced Copy** in its menu also shows. In a narrow window it shows only its icon. To hide it, right-click the title bar and turn off **Execution Host**. The same choices are always under **Workspace → Run On** and when you right-click **Terminal** in the sidebar.

You can switch back and forth. Running tasks, open terminals and chats you’ve started stay where they are, and the synced copy is kept. Files you save while on **This Mac** aren't sent. When you switch back to a host you already sync to, Pre updates its synced copy in the background, or once it reconnects.

To use another host just once, choose **Workspace → Tasks → Run Task with Options…** or **Workspace → New Terminal with Options…**.

The choice is remembered per workspace on this Mac only. Work on **This Mac** needs no connection. Pre connects to a host when the workspace needs it, so you don’t have to open **Settings → Hosts** first.

If you remove the chosen host, the button shows a warning and nothing runs until you choose again. Pre never switches to another place by itself. **Rerun** also stays with the host a task ran on; to run that task elsewhere, use **Run Task with Options…**.

To change it for one run, choose **Run Task with Options…**. Pick the task and where to run it, check the destination shown, then click **Run** (**Run on** the host for a host). Your workspace choice stays as it was.

### Remote builds on a host

When you run a task on a remote host (macOS or Linux), it uses the synced copy. In a [worktree](10-execution-hosts.md#worktrees-on-a-host), it runs on that branch as it is, nothing is sent first, and the approval names the branch.

- **Trust review**: Pre shows the host and command before the first run, and asks again if the task definition changes or you pick a different host.
- **Up to date first**: Pre brings the synced copy up to date with your saved files, staged changes and commits, then starts the task. The task’s pane or popup opens right away and shows the progress; **Stop** cancels the start and stops the update at its next step (a step the host has already started finishes). If the task can’t start, its output says why. Only files that differ are written, and ignored files stay, so build caches keep working. If the update fails or stops for a question, the task doesn't start. If a file changed both here and on the host, Pre asks first (see [Files changed on the host](10-execution-hosts.md#files-changed-on-the-host)). Saving and running again while a build is going can change files under it, as it does locally.
- **New files**: Pre asks about files Git doesn't track yet before the task starts. Allow the ones it needs or skip them; skipped files aren't asked about again (see [What is sent](10-execution-hosts.md#what-is-sent)).
- **Diagnostics and changed revisions**: Compiler paths from the synced copy map back to your local workspace in **Problems** and task output. If you edit a file locally after a build starts (including while disconnected), or if a diagnostic came from the host's own version of a file, Pre flags it and asks before jumping to a potentially shifted line.
- **Disconnect, window close, and recovery**: Builds belong to the host and keep running if SSH drops, you close the window, or you quit Pre. Reopening the workspace reattaches to running builds and replays missed output without duplicating the run. Closing a running build's entry or clicking **Stop** cancels the remote process group. If Pre can’t confirm cancellation, choose **Keep** to try again later or **Remove from Pre** to forget the run on this device. The build may still be running on the host. **Rerun** brings the synced copy up to date again first. Generated files stay remote.

## Context menu

Right-click (or Control-click) on Mac—or touch and hold / secondary-click on iPad—in a terminal, task output, or **Problems** for:

- **Open** a `path:line` link under the pointer (or at the selected line in iPad task output).
- **Copy**, **Paste** (while running), and **Select All**.
- **Clear Screen** and **Clear Scrollback** (in terminals).
- **Terminal only**: **Rerun** a finished local command (Mac), **New Terminal Here** / **New Terminal on <host>**, **Copy Remote Path** (for host terminals), and **Open Folder** / **Reveal in Finder** (Mac local terminals).
- **Task and Problems**: **Stop Task** or **Rerun Task**, **Show Problems**, **Edit Task…** (Mac) / **Edit tasks.json** (iPad), and **Open** / **Open in Pane** / **Open Folder** on problem rows and file headers.
- **New Chat with Output** or **Add to Chat** (Mac) to attach the output (or just the selected text) to a chat.

## Choose a host on iPad

The location button, beside **⋯** in the toolbar, sets the host this project’s tasks, terminals and new chats run on. It says **Choose Host** (only an icon when space is tight) until you choose one. Tap it, then tap a host. After that it’s an icon, and its menu marks the chosen host. A small ↑ on the icon means a sync is taking more than a moment; **Synced Copy** in the menu shows the current step. With a [worktree](10-execution-hosts.md#worktrees-on-a-host) chosen, it shows the host and branch, such as **nuc · quiet-harbor**. Each project remembers its own host on this iPad. Running tasks and open terminals stay where they started. If you remove the chosen host, the button says **Choose Host** again, and nothing runs until you do.

- **Retrieve Changed Files** appears when the last sync found files changed on one of your hosts, even one you haven’t chosen. The button shows a dot when sync is paused on a host.
- **New Worktree** makes a worktree on the chosen host and switches to it. **Worktrees** makes one with a name you choose, or cleans or deletes its worktrees.
- **Synced Copy** has **Update Synced Copy**, files not sent, **Pause Syncing** (to stop sending saves until you turn it off), and moving or removing the [synced copy](10-execution-hosts.md#the-synced-copy).
- **Add Host…** (when no hosts are set up yet) adds a host, chooses it for this project and opens **Settings → Hosts**, where you trust its key. Otherwise **Manage Hosts…** opens **Settings → Hosts** directly.

To hide or show the button, open **⋯ → Customize Toolbar…** and switch **Execution Host**. The same choices are always in **Workspace (⋯) › Run On**.

## Tasks on iPad

The iPad reads the same tasks as the Mac: the project's `.pre/tasks.json` and tasks detected from its build files. Open **⋯ → Tasks** and tap a task to run it. Tasks found in build files appear under **Detected**. Workspace tasks also appear in the sidebar. Choose **Edit Workspace Tasks…** to open `.pre/tasks.json` or create it from an example. In the command palette (**⌘L**), search for **Run Task** or a task’s label.

For one-tap access, open **⋯ → Customize Toolbar…** and turn on **Run Task**. Use the arrow to select a task, then tap ▶ to run it. The button changes to **Stop** during a run. Pre remembers your selection per project, including tasks run from elsewhere. With no tasks, **Configure Task** opens the workspace tasks file.

Tasks run on the project’s host, never on the iPad itself. With no host chosen, the task’s pane shows **Choose Host**. The first run of a task shows its command, the host and the folder; tap **Run on** the host to approve. The approval covers that task in this project on that host, and Pre asks again when the task changes or you pick another host.

A task's pane shows its status, command, host and folder. Its header has **Stop** while it runs and **Rerun** after. **Rerun** uses the host the task last ran on, even if you have since chosen another. If that host was removed, choose another and start the task from **⋯ → Tasks**. The button stays dimmed while the new run is being sent. To remove a detected task’s run, touch and hold its sidebar row and choose **Close Build**; Pre asks first if it is still running. Tap a line with a `path:line` location, or a problem below the output, to open the file at that line. Remote compiler paths map back to your local project, and diagnostics for files edited after the build started are flagged as **Changed since run** and confirm before jumping. **Problems** lists every reported error and warning by file. The same 2 MB output and 1,000-problem limits apply.

When a host is chosen, tasks run in the project's [synced copy](10-execution-hosts.md#the-synced-copy) there, updated first. Pre asks before it sends unsaved edits or new files. Generated files stay on the host. Without a host (or while offline), local editing and Git remain available.

## Review changes on Mac

In a local workspace terminal or task, click the **Changed Files** button in the pane header to check for changes while it runs or view changed files after it finishes (right-click the pane header to show or hide it). These changes are already in your folder. Choose **Revert…** for a file to review what would be restored and choose which overlapping edits to keep. The comparison includes other edits made in the folder during the same period.

For changes made on a host, use [Retrieve Changes](05-git.md#retrieve-changes).
