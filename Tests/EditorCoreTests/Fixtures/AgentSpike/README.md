# Agent spike recorded fixtures

Recorded on 2026-11-23 against:
- Claude Code `2.1.329` (`/Users/developer/.local/bin/claude`)
- Codex CLI `0.171.0` (`/Users/developer/.local/bin/codex`)

Personal identifiers (home directory, temp paths, email, org) were scrubbed.

## Codex (`codex-cli 0.171.0`) — all live-recorded

- `codex-start-edit.jsonl`: `codex exec --json --sandbox workspace-write --skip-git-repo-check ...` (thread start, agent message, `command_execution`, `file_change` update on `hello.txt`, final message, `turn.completed`).
- `codex-resume.jsonl`: `codex exec resume <thread_id> --json --skip-git-repo-check ...` (follow-up reusing the thread ID).
- `codex-tool-fail.jsonl`: `codex exec --json --sandbox workspace-write --skip-git-repo-check ...` (`command_execution` exiting 1 with `status: "failed"`).
- `codex-sandbox-denied.jsonl`: `codex exec --json --sandbox read-only --skip-git-repo-check ...` (read-only sandbox blocking a write without prompting).
- `codex-missing-login.jsonl` & `codex-missing-login.stderr`: `codex exec --json` with an empty `CODEX_HOME` (WebSocket + HTTPS 401 retries, `turn.failed` 401 Unauthorized, stderr logs).
- `codex-cancel.jsonl`: `codex exec --json` killed with `SIGTERM` (`-15`) mid-`command_execution`.
- `codex-appserver-approval.jsonl`: `codex app-server --stdio` JSON-RPC 2.0 session with `approvalPolicy: "untrusted"`, capturing live `item/commandExecution/requestApproval`, host `"accept"` response, `serverRequest/resolved`, `item/agentMessage/delta`, and `turn/completed`.

### Live-recorded through Pre (2026-11-27, step 19d, `codex app-server`, folder scrubbed to `/workspace/repo`)
- `codex-appserver-live-session.jsonl` / `.stdin`: one process, two threads, `approvalPolicy: "untrusted"`. Chat 1: `touch probe.txt` asked `item/commandExecution/requestApproval` with `availableDecisions` `accept`, an execpolicy amendment and `cancel` (no `decline`), answered `accept`. Chat 2: "Say hi", a story steered mid-reply with `turn/steer`, and a story stopped with `turn/interrupt` (`turn/completed` status `interrupted`). `account/*` and `remoteControl/*` notifications removed.
- `codex-appserver-live-resume.jsonl` / `.stdin`: a new process after relaunching Pre, `thread/resume` of chat 1, and a follow-up that remembered `probe.txt`.

- `codex-appserver-live-stop-deny.jsonl` / `.stdin` (2026-11-27): a story stopped with `turn/interrupt`, an immediate "Reply with one word: done" on the same thread, then a command approval answered `cancel` by Deny (no `decline` offered) that ended the turn `interrupted`.

## Claude Code (`2.1.329`)

### Live-recorded
- `claude-missing-login.jsonl`: `claude -p --output-format stream-json --verbose` with an empty `CLAUDE_CONFIG_DIR` (`system:init`, `assistant` `error: "authentication_failed"`, `result` `is_error: true`).
- `claude-tool-and-rate-limit.jsonl`: `claude -p --output-format stream-json --verbose --include-partial-messages --permission-mode acceptEdits` (`system:init`, `system:status`, `stream_event` deltas, `assistant` `tool_use` `Read`, `user` `tool_result`, `rate_limit_event` warning + rejected, `assistant` 429 `rate_limit`, `result` `is_error: true` with usage/cost). The account's 5-hour Pro window started at 99% and hit 100% after the first `Read` call.
- `claude-init-cancel.jsonl`: `claude -p --input-format stream-json --output-format stream-json --verbose --permission-mode manual --permission-prompts host` receiving `control_request: initialize`, emitting `control_response: success`, then killed with `SIGTERM` (exit 143).

### Live-recorded through Pre (2026-11-26, step 18, scratch folder scrubbed to `/workspace/repo`)
- `claude-live-host-without-prompt-tool.jsonl`: `--input-format stream-json --permission-prompts host` *without* `--permission-prompt-tool stdio`. The initialize request and user message, sent together on stdin, were accepted, but the Bash and Edit prompts were denied with `system` `permission_denied`. No `control_request` reached the host.
- `claude-live-approval-edit.jsonl` / `.stdin`: the same plus `--permission-prompt-tool stdio`. Claude sent `can_use_tool` for `Edit`, Pre answered `{"behavior":"allow"}`, the edit applied, and the CLI exited when stdin closed after `result`.
- `claude-live-resume.jsonl` / `.stdin`: the follow-up "What did you change?" with `--resume <session_id>` in host mode, which remembered the previous turn.
- `claude-live-get-usage.jsonl` (2026-12-01, Claude Code 2.1.329, Pro account): the `control_response` to `{"subtype":"get_usage","skip_behaviors":true}`, sent right after `initialize` to `claude -p --input-format stream-json --output-format stream-json --verbose` with no prompt (zero turns, zero tokens). `rate_limits.five_hour` / `seven_day` carry `utilization` 0–100 and ISO 8601 `resets_at`. Only the usage response is kept; the `initialize` response (email, organization) was dropped.
- `claude-live-persistent-stop.jsonl` / `.stdin` (2026-11-27, step 19d): one long-lived process, four messages ("Say hi", a follow-up, a story stopped with an `interrupt` control request, "Reply with one word: done"). Shows the interrupt's `control_response`, the stopped turn's late output and `result` `error_during_execution`, and `system init` before every message. Email, account and organization IDs scrubbed.
- `fake-claude.sh`: replays any of these in place of `claude` (see the header comment).

### Schema-matched supplements (to be re-recorded live once the 5-hour Pro quota resets or at Step 18)
- `claude-edit-and-resume.jsonl`: Matches the 2.1.329 `stream-json` envelope for `text_delta`, `Edit` tool use + result, and `result` `is_error: false`.
- `claude-permission-request.jsonl`: Matches the 2.1.329 `stream-json` envelope for `control_request` (`can_use_tool`), rejected `tool_result`, and `result.permission_denials`.

## Antigravity (`agy 1.5.16`)

### Live-recorded through Pre (2026-11-27, agy 1.5.18, step 19d, folder scrubbed to `/workspace/repo`)
- `antigravity-live-shared.jsonl` / `.stdin`: one `agy acp` process and two chats. Chat 1: "Say hi", a follow-up, a story stopped with `session/cancel` (`cancelled`) and an immediate "Reply with one word: done". Chat 2: "Say hello", then `sleep 8 && echo finished` (Allow) with "Also say the word banana." sent while it ran. Agy answered the first prompt (id 503) at once and the steered one (id 510) after the reply.
- `antigravity-live-shared-resume.jsonl` / `.stdin`: a new process after relaunching Pre, `session/resume` of chat 1, and a follow-up that remembered the first message.

### Live-recorded (2026-11-26, step 19b, scratch folder `/tmp/agy-spike-work`)
- `antigravity-live-start.acp`: `agy acp` over stdio. `<< ` lines are what the client wrote, `>> ` lines what the CLI printed. `initialize` (protocol 1, `loadSession`, `sessionCapabilities.resume`, four `authMethods`), `session/new` (`models`, `modes` default/accept-edits/auto/plan, `configOptions`), then a prompt that wrote `hello.txt` and ran `cat hello.txt`. Each tool sent `session/request_permission` with string ids and options `allow` (`allow_once`) and `deny` (`reject_once`); the edit carried `diff` content. The turn ended with `stopReason: "end_turn"` and usage, and the CLI exited 0 when stdin closed.
- `antigravity-live-resume.acp`: a second process with `session/resume` for the same session ID. The follow-up remembered the file.
- `antigravity-live-models.txt`: stdout of `agy models` (2026-12-22, agy 1.6.1).
- `antigravity-live-config.acp`: `session/new` followed by `session/set_config_option` (`model`, then `thought_level`) and `session/set_model`, with no prompt. The setters ran as ids 3 and 4 here (Pre uses 4 and 5).
- `fake-agy.sh`: replays them in place of `agy` and reads a stdin line wherever the client wrote one. `FAKE_AGY_SIGNED_OUT=1` answers the session request with a synthetic `-32000` "Authentication required" error (not recorded live). `FAKE_AGY_STDIN_LOG` collects what Pre wrote.
- `fake-codex-server.sh`: synthetic `codex app-server` holding several threads in one process (step 19d); see its header for the prompt keywords and log variables.
