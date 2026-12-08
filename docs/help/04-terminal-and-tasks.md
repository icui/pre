# Terminal, tasks and problems

Run interactive shells, define repeatable build or test tasks, and jump straight from compiler errors to source lines.

## Terminals

| Action | How |
| --- | --- |
| Show or hide the terminal | `⌘J` |
| Open another shell | **File → New Terminal** (or `⌘N` while a terminal pane is focused) |
| Clear the screen | `⌘K` (with the terminal focused) |
| Close and end the shell | Click **×** or press `⌘W` (asks first if a command is still running; moves to past terminals) |
| Hide while keeping the shell alive | Click **−** (Minimize to Sidebar) or pinch in |

With the on-device model on, a finished command or a closed shell gets a short title from the commands it ran. The title replaces the terminal's name in the sidebar, Past Terminals and the chat Context picker once you move focus and the pointer out of the sidebar.

Choose whether terminals, task output, **Tasks** and **Problems** open in a **Pane** or as a **Popup** under **Settings → Sidebar → Where Entries Open → Terminal** (defaults to **Pane**).

## Define a task

Choose **Tasks → Configure Tasks** to add a task in the form editor, or **Tasks → Edit Workspace Tasks** to edit `.pre/tasks.json` directly. Workspace tasks override global tasks with the same label.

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

## Run and inspect

1. Press **⌘L** and type a task’s label (for example `Build`), then press **Return**. Review and trust the command if Pre asks on first run.
2. Watch streaming output in the running-build entry; click **Stop** to cancel or **Rerun** after it exits.
3. Press **⇧⌘M** to open **Problems** and click any reported error or warning to jump to its file and line.

To run a task with one click, turn on **Run Task** by right-clicking the title bar. It runs the selected workspace task and turns into **Stop** while a task is running. Its arrow menu picks another workspace task or opens **Configure Tasks…**, and running a workspace task any other way also selects it. With no workspace tasks, the button reads **Configure Task**.

Closing a task’s pane with **×** or **⌘W** stops the task if it is running (asking first) and clears its output and problems; the task stays in the sidebar, ready to run again.

## Context menu

Right-click (or Control-click) in a terminal or task output for:

- **Open** a `path:line` link under the pointer.
- **Copy**, **Paste** (while running), and **Select All**.
- **Clear Screen** and **Clear Scrollback**.
- **Terminal only**: **Rerun** a finished command, **New Terminal Here**, **Open Folder** in Pre, and **Reveal in Finder**.
- **Task only**: **Stop Task** or **Rerun Task**, **Show Problems**, and **Edit Task…**.
- **New Chat with Output** or **Add to Chat** to attach the output (or just the selected text) to a chat.
