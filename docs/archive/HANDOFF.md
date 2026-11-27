

## Step 19 live check · 2026-11-26

- **Request** — The human confirmed exactly two Codex turns in a scratch folder.
- **Verified** — Opened build/Pre.app on a fresh workspace using an isolated Code profile with provider codex and workspace-write. Sent “Create hello.txt containing spike” and “What does hello.txt contain?” via Return. Codex CLI 0.171.0 created a five-byte file containing exactly `spike`. The resumed turn answered that it contains `spike`. Both JSONL streams and the chat archive reported the same thread ID. Saved the path-normalized streams in Tests/EditorCoreTests/Fixtures/AgentSpike/codex-live-{start,resume}.jsonl.
- **Note** — This write used a shell command. Codex reported command execution without a file_change event, so Pre lacked an edit event for its review badge. Carry shell-created files into step 20’s workspace change detection. Live sign-in and Stop remain untested. Stop and signed-out UI were fixture-verified.
- **Next** — Start 19b per Current state.
