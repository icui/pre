# Terminal, tasks and problems

Press ⌘J to show or hide the terminal. Use **New Terminal** for another shell. Choose where terminals open under **Settings › Sidebar › Open Terminals In**, and builds under **Open Builds In**. With the terminal focused, ⌘K clears the screen.

Closing a terminal's pane with ⌘W or its × button ends the shell, and the terminal moves to past terminals. If a command is still running, Pre asks before terminating it. To put the pane away and keep the shell, click − (Minimize to Sidebar) instead.

Closing a task's pane stops the task if it's running (Pre asks first) and clears its output and problems. The task stays in the sidebar, ready to run again.

## Define a task

Choose **Tasks → Configure Tasks** to create a task, or **Tasks → Edit Workspace Tasks** to edit `.pre/tasks.json`. For example, this file defines a task for a Swift package.

```json
{
  "version": 1,
  "tasks": [
    { "label": "Build", "command": "swift", "args": ["build"] }
  ]
}
```

Workspace tasks override global tasks with the same label. Commands start in the main folder by default. Use `cwd` to change directories or `env` to supply environment variables. Use `shell: true` for shell syntax such as pipes. Use `${file}` for the active file or `${workspaceRoot}` for the main folder.

## Run and inspect

Find the task by label in the unified input. Review the command if Pre asks you to trust it. Open its running entry to see output, stop it, or rerun it after it exits. Press ⇧⌘M to open **Problems** and select a reported location to jump to the source.

## Context menu

Right-click (or Control-click) in a terminal or a task's output for its commands:

- **Open** a `path:line` link under the pointer.
- **Copy**, **Paste** (while the process runs) and **Select All**.
- **Clear Screen** and **Clear Scrollback**.
- In a terminal: **Rerun** for a finished command, **New Terminal Here** in the shell's current folder, **Open Folder** to browse that folder in Pre, and **Reveal in Finder**.
- In a task: **Stop Task** or **Rerun Task**, **Show Problems** when it reported any, and **Edit Task…**.
- **New Chat with Output** or **Add to Chat** attaches the output to a chat. With text selected, they attach only the selection.
