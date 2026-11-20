---
name: build-tasks
description: Implement workspace build detection, task configuration, output and diagnostic navigation.
---

Represent a task by executable, argument list and directory relative to the workspace. Resolve paths against the workspace that started the build. Where multiple manifests match, expose the selected task and retain a user override. Display the command before first execution of a project-supplied task and start it on user action.

Reuse the process runner. Track each run independently so a late exit cannot overwrite a newer result. Keep raw log lines alongside parsed diagnostics and resolve relative filenames against the build directory. Test a path containing spaces, an unrecognized diagnostic, a missing executable and a canceled process with child jobs.
