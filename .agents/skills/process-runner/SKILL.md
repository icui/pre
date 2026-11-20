---
name: process-runner
description: Use when launching any external command (git, gh, claude, codex, user tasks), resolving executables or the login-shell environment, streaming output, or cancelling processes.
---

A Finder-launched app gets a minimal `PATH` that misses `~/.local/bin` (where `claude` and `codex` install) and `/opt/homebrew/bin` (`gh`). Capture the user's login-shell environment once per launch by running their shell as a login, interactive shell that prints `env -0`, with a timeout, and fall back to the inherited environment plus common bin directories. Apply the user's `PATH` override from Settings on top. Resolve executables against that environment and report which path and version were found.

Every launch takes an executable, an argument array, a working directory and environment additions. Never build a shell string from user or file data. Stream stdout and stderr incrementally on a background queue and deliver lines to the main actor in order. Handle a final line without a newline and invalid UTF-8.

Start each process in its own process group (via `posix_spawn` attributes, since `Process` cannot) so cancellation reaches child jobs: send SIGTERM to the group, then SIGKILL after a short grace period. Reap the process and report a distinct cancelled outcome. Close stdin unless the caller provides input, so tools never block waiting for a prompt. Give each run an identifier so a late exit cannot overwrite a newer run's state.

Test with fixture shell scripts in a directory containing spaces: output on both streams, a partial final line, a spawned child that outlives a plain SIGTERM to the parent, a missing executable, and a non-zero exit.
