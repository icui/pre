---
name: agent-sessions
description: Use when integrating the installed Codex or Claude Code CLIs with the agent panel, including event parsing, follow-ups and resume, approvals, attached context, and change review.
---

Probe the selected binary's version and help, then choose a supported streaming and session mechanism for that version. Record real output as fixtures before writing a parser, and re-record when a supported version changes. Keep provider-specific command construction, event parsing, approval requests and resume identifiers in the adapter. Give the panel common events for assistant text, tool activity, file edits, approval requests, completion and failure.

Candidate mechanisms, from `--help` of claude 2.1.329 and codex-cli 0.171.0 (verify against fixtures before relying on them):

- Claude Code: `claude -p --output-format stream-json --verbose`, with `--input-format stream-json` for a long-lived session, `--resume <session-id>` or `--session-id <uuid>` for follow-ups, and `--permission-mode` / `--permission-prompts` for approval handling.
- Codex: `codex exec --json` for JSONL events, `codex exec resume <id>` for follow-ups, and `--sandbox` for the execution policy. `codex app-server` is experimental; consider it only if `exec` cannot represent approvals.

Preserve the installed tool's own configuration and permission settings; never pass bypass flags such as `--dangerously-skip-permissions` by default. When interactive approval cannot be represented, show the active permission mode before launching. There is no sign-in inside the app: on a missing login, tell the user which command to run in a terminal.

Launch through the process runner with the workspace directory and pass prompt text as data. Show exactly which selection or files the user attached. Bind each run to its workspace and provider. Snapshot files before a run so changes can be reviewed and reverted without Git. Route edits through the same disk-change handling as external edits. Exercise fragmented events, stderr, missing binary, missing login, cancellation and a follow-up with fixture executables. Record which versions also passed a live smoke test.
