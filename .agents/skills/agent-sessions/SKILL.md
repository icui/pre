---
name: agent-sessions
description: Use when integrating the installed Codex or Claude Code CLIs with chat views and chat smart entries, including event parsing, follow-ups and resume, approvals, attached context, plans, and change review.
---

Probe the selected binary's version and `--help` (and offline schema generators like `codex app-server generate-json-schema`), then choose a supported streaming and session mechanism for that version. **Never send automated prompts through the user's subscription-backed CLIs during development or tests** — automated probing burns quota and may violate provider terms; use recorded fixtures and fixture shell scripts in `scripts/test.sh`, and leave live end-to-end runs to the human at the Mac. Keep provider-specific command construction, event parsing, approval requests and resume identifiers in the adapter (`Sources/EditorCore/ClaudeEventParser.swift`, `CodexEventParser.swift`). Give the chat view common `AgentEvent` values (`AgentEvents.swift`) for assistant text, tool activity, file edits, approval requests, completion and failure.

Verified mechanisms from Step 8 (`claude 2.1.329`, `codex-cli 0.171.0`):

- **Claude Code (`2.1.329`)**:
  - Streaming: `claude -p --output-format stream-json --verbose [--include-partial-messages] --permission-mode <mode> [--model <model>] [--effort <level>] [--add-dir <dir> ...] [--resume <session-id>]`. Pass prompt text after `--` in one-shot mode, or send `{"type":"user","message":{"role":"user","content":"..."}}` over stdin with `--input-format stream-json`.
  - Approvals: `--input-format stream-json --permission-prompts host` supports the bidirectional SDK control protocol (`control_request` with `subtype: "initialize"` / `"can_use_tool"`, answered with `control_response` `behavior: "allow"|"deny"`). One-shot `--permission-prompts none` auto-denies anything that would prompt and reports denials in `result.permission_denials`.
  - Session ID: `system` (`subtype: "init"`) `session_id` (UUID); follow-ups pass `--resume <session_id>`.
  - Auth & sign-in: `claude auth status` prints JSON (`"loggedIn": true|false`, exit 0/1); signed-out runs emit `assistant` `error: "authentication_failed"` and `result.is_error: true`. Sign in via `claude auth login` in a Pre terminal (Step 13).
  - Cancellation: `SIGTERM` causes exit `143` (`128+15`) or `.cancelled`; treat exit `130`/`143` without a `result` event as `.cancelled`.
- **Codex (`codex-cli 0.171.0`)**:
  - Stable non-interactive streaming: `codex exec --json --sandbox <read-only|workspace-write|danger-full-access> --skip-git-repo-check [--model <m>] [--profile <p>] [--add-dir <dir> ...] -- <prompt>`. Follow-ups: `codex exec resume --json --skip-git-repo-check [--model <m>] -- <thread_id> <prompt>` (note `exec resume` does not take `--sandbox`, `--profile`, or `--add-dir`; it inherits the thread's config).
  - Session ID: `thread.started` `thread_id` (UUID).
  - Approvals: `codex exec` never emits interactive approval prompts (even with `-c approval_policy="on-request"`, out-of-sandbox actions fail immediately). Interactive approvals require `codex app-server --stdio` (JSON-RPC 2.0, marked `[experimental]`), which emits server requests `item/commandExecution/requestApproval` and `item/fileChange/requestApproval` (answered with `{"decision":"accept"|"acceptForSession"|"decline"|"cancel"}`), `serverRequest/resolved`, and streaming `item/agentMessage/delta`. Note that `file_change` uses string `kind` (`"add"|"update"|"delete"`) in `codex exec` vs object `kind: {"type":"..."}` with inline `diff` in `app-server`.
  - Auth & sign-in: `codex login status` prints `Logged in using ChatGPT` (exit 0) or `Not logged in` (exit 1). Check it before launching `codex exec` because unauthenticated `codex exec` retries 401 Unauthorized across WebSocket and HTTPS (~15s) before emitting `turn.failed`. Sign in via `codex login` in a Pre terminal (Step 13).
  - Cancellation: `SIGTERM` terminates immediately with `-15` (`.signaled(SIGTERM)` / `.cancelled`).

Preserve the installed tool's own configuration and permission settings; never pass bypass flags such as `--dangerously-skip-permissions` or `--dangerously-bypass-approvals-and-sandbox` by default. When interactive approval cannot be represented, show the active permission/sandbox mode in ordinary language before launching. There is no sign-in inside the app: on a missing login, offer a button that runs the provider's sign-in command in a Pre terminal.

Launch through the process runner in the window's main folder and pass prompt text as data (after `--` or over JSON stdin). Pass reference folders only through `--add-dir` (never by changing the working directory). Show exactly which selection or files the user attached. Bind each run to its workspace and provider. Snapshot files before a run so changes can be reviewed and reverted without Git. Route edits through the same disk-change handling as external edits. Exercise fragmented events, stderr, missing binary, missing login, cancellation and a follow-up with fixture executables and recorded streams.

## Chats in the sidebar and main area

A chat is a smart entry, not a panel. Map the common events to its badge (`AgentBadgeState`): running, needs you (an approval or question), ready for review, done, failed. Active chats are persistent entries; a finished chat becomes a non-persistent past chat, and its agent activity is a signal for the curated ranking. The chat view opens in a split or a popup like any entry and can be targeted from the unified input box. The input box's intent preview (AFM3) may propose a message or a target chat, but it sends nothing until the user confirms, and it never answers an approval.

Keep "Is it running?" separate from "Have I reviewed its edits?": a stopped or failed run keeps its transcript, changed files and last reported action reachable together. Start with one writing run per workspace and queue a second one with a visible reason. Review a run against its pre-run snapshot, not against Git, so edits made before the prompt aren't attributed to the agent; label changes "observed during this run" when their author is uncertain.

Before Send, describe the effective permissions in ordinary language (whether edits apply immediately, which actions prompt), based only on what was verified for the installed version. Keep the agreed goal and intended outcome with the chat so review can judge the run against it, and so a saved plan's priorities and blockers can be read without the transcript.

## Chat implementation (Step 17)

- `ChatSession` (`ChatSessions.swift`) reduces `AgentEvent`s into the transcript and `AgentRunState`. Deltas append to the streaming assistant message, notices (tools, edits, stop, failure) break it, and a running turn queues follow-ups. `ChatSession.entry` maps the badge: running, needs you, review (eye), failed (warning). A finished chat is non-persistent with "Finished …".
- Chat adapters conform to `ChatAdapter` (`ChatAdapters.swift`) and return `AsyncStream<AgentEvent>`. Step 18 and later should add CLI providers to `ChatProvider` and implement the same protocol over the process runner and the step 8 parsers.
- Help context: `HelpContextSelector` picks a `docs/help` section only when the question shares a word with a topic title or section heading. For CLI agents, pass the topic's bundled path rather than the text.
- Project plan: `ProjectPlan` (`ProjectPlan.swift`) parses Plan-profile replies and `.pre/plan.md` (`1. [ ]`/`[~]`/`[x]` status boxes). AFM3 often wraps the plan in a ```` ```markdown ```` fence, bolds labels (`**Goal**:`), and nests `- Blockers: None` under each step; the parser handles all three (step-level blockers become `Step title: blocker`). Prose after the Blockers bullets ends the section. Start in Chat fills the composer with `delegationPrompt(for:)` (step, "done when", goal, blockers) without sending, so the profile can still be chosen.
