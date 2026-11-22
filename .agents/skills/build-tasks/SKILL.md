---
name: build-tasks
description: Use when implementing user-defined tasks, including tasks.json loading, variable substitution, launching from the unified input box and menus, running-build smart entries, run/stop/rerun, task output and file-location links.
---

Tasks are defined by the user, never inferred. Do not bundle toolchains or detect project types. A task has a label, a command, an argument list, optional environment, and a working directory relative to the workspace. Load the main folder's `.pre/tasks.json` (reference folders have no tasks) and the global tasks file. `.pre/` is hidden in the explorer, so provide an Edit Tasks command and a command that writes a commented example. When labels collide, the workspace task wins, and the unified input box shows each task's source. A malformed file reports its error and leaves tasks from the other file usable. Reload on file change.

Substitute variables (workspace root, current file, line, column, selection) into each argument after parsing. Execute the command directly with its arguments. Use the user's shell only when a task sets `shell: true`, and then quote substituted values. Resolve the executable through the shared environment lookup. Show the resolved command before the first run of a workspace-supplied task, and ask again when its command changes.

Tasks are found through the unified input box's deterministic matches (never waiting on the model) and the menu bar. An active run is a persistent running-build smart entry with streamed output, exit status, Rerun and Stop; a left swipe on it asks first while it runs. A command that ends on its own stays marked Exited with its output until closed. The workspace root variable is the main folder; the current file may be in a reference folder, so substitute its absolute path.

Reuse the process runner. Track each run independently so a late exit cannot overwrite a newer result. Keep raw output. Detect `path:line[:column]` links generically rather than parsing toolchain-specific formats, and resolve relative paths against the task's working directory. A link opens the file as a smart entry at its remembered location, and build errors feed the curated sidebar ranking. Test a path containing spaces, an unset variable such as no current file, a missing executable, a malformed tasks file, and a canceled process with child jobs.
