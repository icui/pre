---
name: build-tasks
description: Use when implementing user-defined tasks, including tasks.json loading, variable substitution, the task picker, run/stop/rerun, task output and file-location links.
---

Tasks are defined by the user, never inferred. Do not bundle toolchains or detect project types. A task has a label, a command, an argument list, optional environment, and a working directory relative to the workspace. Load the workspace `.pre/tasks.json` and the global tasks file. When labels collide, the workspace task wins, and the picker shows each task's source. A malformed file reports its error and leaves tasks from the other file usable. Reload on file change.

Substitute variables (workspace root, current file, line, column, selection) into each argument after parsing. Execute the command directly with its arguments. Use the user's shell only when a task sets `shell: true`, and then quote substituted values. Resolve the executable through the shared environment lookup. Show the resolved command before the first run of a workspace-supplied task, and ask again when its command changes.

Reuse the process runner. Track each run independently so a late exit cannot overwrite a newer result. Keep raw output. Detect `path:line[:column]` links generically rather than parsing toolchain-specific formats, and resolve relative paths against the task's working directory. Test a path containing spaces, an unset variable such as no current file, a missing executable, a malformed tasks file, and a canceled process with child jobs.
