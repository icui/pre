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

With the on-device model on, a finished command or a closed shell gets a short title from the commands it ran. The title replaces the terminal's name in the sidebar, Past Terminals and the chat Context picker once you move focus and the pointer out of the sidebar.

### Terminals in a worktree or on a host

**Workspace → Run on** sets where this workspace’s tasks and terminals run on this Mac (**This Mac** or a host from **Settings → Hosts**). With a host chosen, the sidebar’s **Terminal** entry shows its name and opens in the workspace’s [synced folder](10-execution-hosts.md#the-synced-folder) there, brought up to date with your saved files first. If it can’t be updated, the terminal still opens and says why. Right-click **Terminal** to switch **Run on**, or to choose **New Terminal in New Worktree** or **New Terminal with Options…**.

Choose **Workspace → New Terminal with Options…** (on iPad, **Workspace (⋯) → New Terminal…**) to override the destination for one shell and pick:

- **Open on**: this Mac, or a host from **Settings → Hosts**. The iPad has no local shell, so it lists hosts only.
- **Folder**: the current workspace on this Mac, or on a host the **Synced Folder** that tasks there use too. **Host Folder** (or **Host Home**) is one of the host’s own folders, without your local edits. **New Worktree** is a separate copy of the files as they are now, and **Join** opens an existing one exactly as it is. On a host you can also **Reattach** to a shell that's still running there.

The first time, Pre asks before sending anything to that host. **Open Terminal Here** in the worktree lists does the same as Join.

A strip above a host terminal shows the host, the shell's current folder, and the running command or the connection's state. A label appears only for exceptions: **Worktree** with its ID, or **Host folder**. Saved files sync to the synced folder automatically while the host is connected (on the Mac, saving connects to the workspace's **Run on** host if needed); choose **Sync Now** from the title bar's host menu (on iPad, **Workspace (⋯)**) to refresh on demand.

- **The shell belongs to the host.** Closing the window, quitting Pre, sleep and a lost connection only detach. Pre reconnects and continues after the last output you saw. Nothing typed while disconnected is sent later. If the connection drops while you type, Pre says your last input may not have arrived and doesn't repeat it.
- **Long output.** The host keeps the last 2 MB for reattaching. The strip says so when earlier output is missing.
- **Ending it.** Type `exit`, or close the terminal on the Mac (on iPad, choose **Close** on its sidebar row; closing its pane only hides it). Pre asks first if a command is still running, also for a terminal you haven’t opened since launch. If the host can't be reached, you can keep the terminal listed or remove it from Pre.
- **Its files stay.** Edits made on a host or in a worktree are never copied into your workspace by themselves; use [Retrieve Changes](05-git.md#retrieve-changes). A worktree you opened a terminal in is marked **Kept** until you release or remove it.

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

In a task popup, **Run** and **Rerun** show output in place. **Edit Task** and **Show Problems** open over the task. Press ⌘W to return.

## Where tasks and terminals run

**Workspace → Run on** sets where this workspace's tasks and terminals run on this Mac:

- **This Mac** runs in your folder and works without Git.
- **A host** from **Settings → Hosts** runs in the workspace’s [synced folder](10-execution-hosts.md#the-synced-folder) there. Tasks and terminals share it.

While **Run on** is set to a host, the title bar shows a button with the host's name. It marks where work runs, not whether the host is reachable right now, and shows progress while files are sent. Click it to see when the synced folder was last updated, choose **Sync Now**, see or retrieve files changed on the host, allow files that weren't sent, open a terminal there, see its worktrees, switch **Run on**, or open **Settings → Hosts**.

The choice is remembered per workspace on this Mac only. When you clone a repository from an execution host with **Use this execution host after cloning** on, **Run on** starts on that host. Local Mac tasks and terminals continue to work offline.

To change it for one run, choose **Run Task with Options…**. Pick the task, the host and the folder, check the destination shown, then click **Run**. Your workspace choice stays as it was.

### Run in a new worktree

**Run in New Worktree** and **New Terminal in New Worktree** use a separate copy of the files as they are now, for a fixed snapshot or a run beside another. It starts without build caches. Find them in **Workspace → Tasks**, the task's page, the **Run Task** menu, the title bar's host menu and the sidebar's right-click menus.

To always run a task that way, turn on **Always run in a new worktree** in **Configure Tasks**, or add it to `tasks.json`:

```json
{ "label": "Clean Test", "command": "swift", "args": ["test"], "worktree": true }
```

### Work in the host's own folder

A project you cloned from a host can use its original folder there. With **Run on** set to that host, choose **Folder → Host Folder** under **Workspace** or in the title bar's host menu (on iPad, **Workspace (⋯)**). Tasks and terminals then run in the host's own files, on the branch the menu shows. Nothing is synced to that folder, so your local edits aren't in it. Choose **Synced Folder** to go back.

### Remote builds on a host

When you run a task on a remote host (macOS or Linux):

- **Trust review**: Pre shows the host and command before the first run, and asks again if the task definition changes or you pick a different host.
- **Up to date first**: Pre brings the synced folder up to date with your saved files, staged changes and commits, then starts the task. Only files that differ are written, and ignored files stay, so build caches keep working. If the update fails or stops for a question, the task doesn't start. If a file changed both here and on the host, Pre asks first (see [Files changed on the host](10-execution-hosts.md#files-changed-on-the-host)). Saving and running again while a build is going can change files under it, as it does locally.
- **New files**: Pre asks about files Git doesn't track yet before the task starts. Allow the ones it needs or skip them; skipped files aren't asked about again (see [What is sent](10-execution-hosts.md#what-is-sent)).
- **Join a worktree**: In **Run Task with Options…** (Mac and iPad), pick an existing worktree on the host to run in it as it is, without your latest edits. Pre never updates or resets it.
- **Diagnostics and changed revisions**: Compiler paths from the host execution copy map back to your local workspace in **Problems** and task output. If you edit a file locally after a build starts (including while disconnected), or if a diagnostic came from the host's own version of a file, Pre flags it and asks before jumping to a potentially shifted line.
- **Disconnect, window close, and recovery**: Builds belong to the host and keep running if SSH drops, you close the window, or you quit Pre. Reopening the workspace reattaches to running builds and replays missed output without duplicating the run. Closing a running build's entry or clicking **Stop** cancels the remote process group. If Pre can’t confirm cancellation, choose **Keep** to try again later or **Remove from Pre** to forget the run on this device. The build may still be running on the host. **Rerun** uses the same kind of folder: the synced folder brought up to date, a new worktree, the one you joined, or the host's own. Generated files stay remote.

### Worktree runs

A worktree run starts from your workspace as it is: the same HEAD, the same staged changes, and your unstaged and untracked files on top, so `git status` in the copy looks like yours. When open files have unsaved changes, Pre asks whether to include them; the editors stay unsaved either way. The copy is a detached checkout in `<project>-worktrees/.pre/<id>/` next to your project. It has no branch and no `.pre` folder, and your index, branches and files don't change.

Each run gets its own worktree, so two tasks running at once never share files. **Rerun** uses the same worktree as it is, or a new one for a task that always runs in a new worktree. To run another task in an existing worktree, choose it under **Folder** in **Run Task with Options…**. Pre shows what's running in it and which workspace files changed since it was made; joining never refreshes it. The same task can't run twice in one worktree.

The task's header shows **Worktree** with its ID and how many files the run changed. Click it to **Reveal in Finder**, **Open in New Window** or **Discard Worktree…**. A worktree with edits stays until you discard it, even after you close the task. Pre never removes a worktree while a task runs in it. When you close a task whose worktree has no edits, Pre removes that worktree, unless you kept it, revealed it in Finder or saved a chat in it.

To see every copy, keep one, or turn one into an ordinary worktree, open **Worktrees** and expand **Execution Worktrees** (see [Execution worktrees](05-git.md#execution-worktrees)).

## Context menu

Right-click (or Control-click) in a terminal or task output for:

- **Open** a `path:line` link under the pointer.
- **Copy**, **Paste** (while running), and **Select All**.
- **Clear Screen** and **Clear Scrollback**.
- **Terminal only**: **Rerun** a finished command, **New Terminal Here**, **Open Folder** in Pre, and **Reveal in Finder**.
- **Task only**: **Stop Task** or **Rerun Task**, **Show Problems**, and **Edit Task…**.
- **New Chat with Output** or **Add to Chat** to attach the output (or just the selected text) to a chat.

## Tasks on iPad

The iPad reads the same tasks as the Mac: the project's `.pre/tasks.json` and tasks detected from its build files. Workspace tasks appear in the sidebar; type a task's label in the command palette to run any of them.

Tasks run on the execution host chosen in **Hosts**, never on the iPad itself. With no host chosen, Pre asks you to choose one. The first run of a task shows its command, the host and the folder; tap **Run Task** to approve. The approval covers that task in this project on that host, and Pre asks again when the task changes or you pick another host.

A task's pane shows its status, command, host and folder, **Stop** while it runs and **Rerun** after. **Rerun** uses the host the task last ran on, even if you have since chosen another in **Hosts**, and stays dimmed while the new run is being sent. Tap a line with a `path:line` location, or a problem below the output, to open the file at that line. Remote compiler paths map back to your local project, and diagnostics for files edited after the build started are flagged as **Changed since run** and confirm before jumping. **Problems** lists every reported error and warning by file. The same 2 MB output and 1,000-problem limits apply.

When a host is chosen, tasks run in the project's [synced folder](10-execution-hosts.md#the-synced-folder) there, updated first. Pre asks before it sends unsaved edits or new files. Generated files stay on the host. Tap **Run in New Worktree** in a task pane for a separate copy, or **Run with Options…** for an existing one or the host's own folder. Without a host (or while offline), local editing and Git remain available.

## Review changes on Mac

In a local workspace terminal or task, choose **Check Changes** while it runs or open **Changed Files** after it finishes. These changes are already in your folder. Choose **Revert** for a file to review what would be restored and choose which overlapping edits to keep. The comparison includes other edits made in the folder during the same period.

For an isolated copy, use **Retrieve Changes** in the worktree menu described in Git help. On Mac, closing or rerunning a task saves its result before the next run starts. Quitting waits for isolated task and terminal results. If a result couldn’t be saved, choose **Current worktree** for the files still there.
