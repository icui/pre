---
name: agent-sessions
description: Use when integrating the installed Codex or Claude Code CLIs with chat views and chat smart entries, including event parsing, follow-ups and resume, approvals, attached context, plans, and change review.
---

Probe the selected binary's version and help, then choose a supported streaming and session mechanism for that version. Record real output as fixtures before writing a parser, and re-record when a supported version changes. Keep provider-specific command construction, event parsing, approval requests and resume identifiers in the adapter. Give the panel common events for assistant text, tool activity, file edits, approval requests, completion and failure.

Candidate mechanisms, from `--help` of claude 2.1.329 and codex-cli 0.171.0 (verify against fixtures before relying on them):

- Claude Code: `claude -p --output-format stream-json --verbose`, with `--input-format stream-json` for a long-lived session, `--resume <session-id>` or `--session-id <uuid>` for follow-ups, and `--permission-mode` / `--permission-prompts` for approval handling.
- Codex: `codex exec --json` for JSONL events, `codex exec resume <id>` for follow-ups, and `--sandbox` for the execution policy. `codex app-server` is experimental; consider it only if `exec` cannot represent approvals.

Preserve the installed tool's own configuration and permission settings; never pass bypass flags such as `--dangerously-skip-permissions` by default. When interactive approval cannot be represented, show the active permission mode before launching. There is no sign-in inside the app: on a missing login, tell the user which command to run in a terminal.

Launch through the process runner in the window's main folder and pass prompt text as data. Pass reference folders only through the provider's extra-directory option (check `--help`; never by changing the working directory). Show exactly which selection or files the user attached. Bind each run to its workspace and provider. Snapshot files before a run so changes can be reviewed and reverted without Git. Route edits through the same disk-change handling as external edits. Exercise fragmented events, stderr, missing binary, missing login, cancellation and a follow-up with fixture executables. Record which versions also passed a live smoke test.

## Chats in the sidebar and main area

A chat is a smart entry, not a panel. Map the common events to its badge: running, needs you (an approval or question), ready for review, done. Active chats are persistent entries; a finished chat becomes a non-persistent past chat, and its agent activity is a signal for the curated ranking. The chat view opens in a split or a popup like any entry and can be targeted from the unified input box. The input box's intent preview (AFM3) may propose a message or a target chat, but it sends nothing until the user confirms, and it never answers an approval.

Keep "Is it running?" separate from "Have I reviewed its edits?": a stopped or failed run keeps its transcript, changed files and last reported action reachable together. Start with one writing run per workspace and queue a second one with a visible reason. Review a run against its pre-run snapshot, not against Git, so edits made before the prompt aren't attributed to the agent; label changes "observed during this run" when their author is uncertain.

Before Send, describe the effective permissions in ordinary language (whether edits apply immediately, which actions prompt), based only on what was verified for the installed version. Keep the agreed goal and intended outcome with the chat so review can judge the run against it, and so a saved plan's priorities and blockers can be read without the transcript.
