# Temporary items

Scaffolding, prototype choices and developer switches that are in the app now and should be reviewed before anyone other than the developer uses Pre. Add an entry in the same step that adds a temporary item, and remove it when the item goes.

**Keep** means a developer or agent tool to keep, hidden from users. **Remove** and **Hide** mean it should go, or move out of sight, once its condition is met.

## Visible in the app

| Item | Where | Why it exists | Plan |
|---|---|---|---|
| **Prototype** menu › Sidebar Contents (Workspace, Mid-task, Overflow, Minimal) | `Sources/Pre/PreApp.swift` (`PrototypeCommands`), `Sources/EditorCore/SidebarFixtures.swift` | Swap the sidebar for sample rows to check layout, scrolling and selection. Kept from step 1, before real entries existed. | Shown only in Pre Dev (bundle ID `dev.ccui.pre.dev`). Remove before release; keep the `-PreSidebarFixture` argument for agents. |
| **Prototype** menu › Localhost Run Proof… | `Sources/Pre/RunProofUI.swift` (`RunProofController`, `RunProofSheet`), `PrototypeCommands` in `PreApp.swift` | Step 38's narrow end-to-end path in a Git workspace: preview and approve tracked edits, install the bundled server (`Contents/Resources/Server`) and send them to it over localhost SSH (key `~/.ssh/pre_localhost_ed25519`, host keys from `/etc/ssh` written to `localhost_known_hosts` in Application Support), run a fixed fixture that waits 12 s and appends a line to the first modified file, Disconnect and Reattach by run ID, retrieve the diff, then Apply or Reject. | Remove the menu item, sheet and fixture once ordinary task, Run on and review controls cover the flow (steps 29, 31, 36, 37). |
| **Prototype** menu › Group Separator (Gap, Line, Gap with Line) | `PreApp.swift`, `SidebarSeparator` in `Sources/Pre/SmartEntrySidebar.swift` (`PreSidebarSeparator`) | Compare separator styles. Gap with Line was chosen and is the default. | Remove the menu item and the unused styles once the human confirms Gap with Line. |

## Launch arguments and defaults (not visible)

Set with `open "build/Pre Dev.app" --args -Key value` or `defaults write dev.ccui.pre.dev Key value` (`dev.ccui.pre` for the installed Pre).

| Key | Where | What it does | Plan |
|---|---|---|---|
| `PreAgentFixturesOnly` (`YES`) | `fixtureGuarded` in `Sources/Pre/ChatsUI.swift`; set by `scripts/open-fixture-app.sh` | Chats run only `fake-*` scripts at absolute paths. Any other Claude, Codex or Antigravity binary resolves to a missing path, so app checks can't reach a real provider. | Keep (agent tool). |
| `PreSidebarFixture` (`midTask`, `overflow`, `minimal`, `workspace`) | `WorkspaceWindow.swift`, `PreApp.swift` | Same as Prototype › Sidebar Contents; used by agents for quick looks. | Keep. |
| `PreIntelligenceFixture` (any name, or `unavailable`) | `Sources/Pre/IntelligenceCoordinator.swift` | Replaces the on-device model with recorded intent and ranking answers, or simulates it being unavailable. | Keep. |
| `PreGHExecutable` (absolute path) | `ghExecutable` in `Sources/Pre/GitHubWorkspace.swift` | Runs this script instead of `gh`, for GitHub checks with `Tests/EditorCoreTests/Fixtures/gh/fake-gh.sh`. | Keep (agent tool). |
| `PreiPadFixture` (`sample`) | `SampleFixture` in `Sources/PreiPad/PreiPadApp.swift`; pass after the bundle path to `scripts/launch-ipad-sim.sh` | Writes an app-managed `Sample` project into the simulator app's Documents and reopens it, for iPad simulator checks without tapping. | Keep while the iPad app has no UI automation. |
| `PreiPadLayout` (`split`, `diff`, `diff-narrow`) | `LayoutFixture` in `Sources/PreiPad/PreiPadApp.swift`; use with `PreiPadFixture sample` | `split` replaces the open project's layout with README in a pane, the project folder split to its right and the guide as a popup, so one capture shows panes, a split and a popup. `diff` shows the sample's `Changes.patch` previewed as a diff (Split in a wide pane); `diff-narrow` adds the project folder beside it so the diff falls back to Unified. Copy a larger patch over `Documents/Sample/Changes.patch` in the app container for large-patch checks. | Keep while the iPad app has no UI automation. |
| `PreiPadGitProbe` (`YES`), `PreiPadGitProbeNetwork` (`YES`), `PreiPadGitProbeStress` (count) | `GitProbe` in `Sources/PreiPad/GitProbe.swift`; run by `scripts/verify-ipad-git.sh` | Step 11's embedded Git evaluation: commits in `Documents/GitProbe` and checks reading, locks, unsupported repositories and the Keychain, with HTTPS checks against github.com and self-signed.badssl.com when Network is set, and writes `Library/Application Support/GitProbe.json`. Stress makes repeated 1 MB commits in `Documents/GitStress` for kill tests. | Keep for step 40's physical iPad checks; remove once step 12's Git UI and tests cover embedded Git. |
| `PreiPadHostProbe` (`key`, `run`) | `HostProbe` in `Sources/PreiPad/HostProbe.swift`, `EmbeddedHostChecks` in `Sources/PreSSH/EmbeddedHostChecks.swift`; run by `scripts/verify-ipad-ssh.sh` | Step 23's embedded SSH checks in the simulator: `key` writes the device public key to `Library/Application Support/HostProbe/device_key.pub`; `run` reads `HostProbe/config.json` and a variant server build, checks unknown and changed host keys, refused and missing keys, a missing remote command, reconnect, busy mismatch, idle upgrade, cancel and network failures against localhost and an alias's host, and writes `HostProbe/result.json`. The script authorizes the device key on both hosts for the run only (`pre-ipad-simulator`). | Keep for step 42's physical iPad checks; remove once the iPad Hosts UI is exercised by UI automation or step 42 replaces it. |
| `PreiPadGitRemoteProbe` (base URL), `PreiPadGitRemoteProbeUntrusted` (URL) | `GitRemoteProbe` in `Sources/PreiPad/GitRemoteProbe.swift`; run by `scripts/verify-ipad-git-remotes.sh` (server: `scripts/git-http-remote.py`) | Step 13's remote checks: clones a private repository from a local authenticated HTTP server into `Documents/GitRemoteProbe`, then fetch, pull, an offline commit and push, a refused token, a rejected push, a conflicting pull resolved and pushed, and a push whose reply is dropped, coordinating with the script through `Library/Application Support/GitRemoteProbe`. Untrusted adds a self-signed certificate check. | Keep for step 44's physical iPad checks; remove once UI automation or step 44 covers remotes. |
| `PreiPadClone` (`YES`) | `RootView` in `Sources/PreiPad/RootView.swift` | Opens Clone Repository at launch, for simulator looks without tapping. | Keep while the iPad app has no UI automation. |
| `PreiPadHosts` (`YES`) | `RootView` in `Sources/PreiPad/RootView.swift` | Opens Hosts at launch, for simulator looks without tapping. | Keep while the iPad app has no UI automation. |
| `PreRunProofSSHKey` (absolute path) | `RunProofController` in `Sources/Pre/RunProofUI.swift` | Private key for Localhost Run Proof instead of `~/.ssh/pre_localhost_ed25519`. | Remove with Localhost Run Proof. |
| `PreSwipeDebug` | `Sources/Pre/SwipeController.swift` | Logs swipe frames and state. | Keep. |
| `PreAnimationScale` | `SwipeController.swift` | Slows or speeds swipe animation for frame-by-frame captures. | Keep. |
| `PreIntelligenceDebug` | `IntelligenceCoordinator.swift` | Logs on-device model decisions and timing. | Keep. |

## Test-only switches

| Item | Where | Plan |
|---|---|---|
| `fake-claude.sh` (`FAKE_CLAUDE_FIXTURE`, `FAKE_CLAUDE_ARGS_LOG`, `FAKE_CLAUDE_STDIN_LOG`, `FAKE_CLAUDE_DELAY`) | `Tests/EditorCoreTests/Fixtures/AgentSpike/fake-claude.sh` | Keep. Stands in for `claude` in tests and in app checks (`-PreSettingsPath` with `agent.claude.binary` pointing at it) so no real CLI runs. |
| `fake-gh.sh` (state in `/tmp/pre-fake-gh` or `FAKE_GH_DIR`: `auth`, `prs.json`, `review-threads.json`, `reviews`, `create`, `delay`, `logs/<job id>.txt`; logs `args.log`, `body.txt`) | `Tests/EditorCoreTests/Fixtures/gh/fake-gh.sh` | Keep. Stands in for `gh` (auth status, pr list, pr create, run view --log-failed, api graphql reviewThreads) in Pre Dev checks via `-PreGHExecutable`. |
| `PRE_LIVE_AFM3=1` | `Tests/EditorCoreTests/InterfaceIntelligenceTests.swift`, `Tests/EditorCoreTests/LiveGroundingBenchmark.swift` | Keep. Opt-in live on-device model benchmarks (intent and search grounding); off by default so tests never depend on the model. |
| `PRE_LIVE_SSH=1` | `Tests/EditorCoreTests/LiveLocalhostRunProof.swift` | Keep until step 42 replaces it with device checks. Opt-in proof over real localhost SSH against the server packaged in `build/server` (needs Remote Login and `~/.ssh/pre_localhost_ed25519` authorized with `restrict,from="127.0.0.1,::1"`). Prints `[PROOF]` timings and bytes for cold and warm transfers on a clone of this repository. |
| `PRE_LIVE_EMBEDDED=1` | `Tests/EditorCoreTests/LiveEmbeddedSSH.swift` | Keep with `PreiPadHostProbe`. Runs the same `EmbeddedHostChecks` on the Mac against localhost with `~/.ssh/pre_localhost_ed25519`, and compares the error kinds with the OpenSSH fixtures in `recovery.json`. |
| `PRE_LIVE_DEPLOY=1` (`PRE_LIVE_LINUX`, `PRE_LIVE_LINUX_KEY`, `PRE_LIVE_LINUX_KNOWN_HOSTS`) | `Tests/EditorCoreTests/LiveServerDeploy.swift` | Keep. Opt-in deployment proof over real SSH on localhost and a Linux host: clean install, reuse, damaged copies, unsupported pairs, MCP, two projects, busy, uncertain and idle upgrade. It stops every `pre-server` of the account on each host. |
| `PRE_LIVE_HOSTS=1` (`PRE_LIVE_ALIAS`, default `nuc`) | `Tests/EditorCoreTests/LiveHostConnect.swift` | Keep. Opt-in step 22 check of the Mac transport over real SSH: localhost (manual, trusted through a scratch known-hosts file) and an alias from `~/.ssh/config`: unknown and changed keys, missing and refused keys, cancel, reconnect after a killed bridge, a busy mismatch held by an open session, idle upgrade. It stops every `pre-server` of the account on each host. |

`ChatProvider.fixture` and `FixtureChatAdapter` (`Sources/EditorCore/ChatAdapters.swift`) replay a scripted reply for tests; the model picker no longer offers them (human, 2026-12-07). Keep for tests.

`Tests/EditorCoreTests/Fixtures/AgentSpike/fake-codex-server.sh` is a synthetic `codex app-server` holding several threads (`wait`, `run` and `crash` in the prompt; `FAKE_CODEX_LAUNCH_LOG`, `FAKE_CODEX_STDIN_LOG`). `fake-claude-server.sh`, `fake-agy.sh` and `fake-agy-server.sh` in the same folder stand in for the persistent Claude process and Antigravity. Keep all of them for offline adapter tests and bundled-app checks.

## TextKit 2 validation

**Remove** the iPad `-PreTextKit` sample editor (`TextKitLab`, iOS only), `TextKitSample`, temporary PreProbe files and the iPad launch branch after the physical iPad comparison in step 41 and the iPad editor switch. The Mac editor runs on TextKit 2 and has no prototype access (step 3). See [measurements and launch commands](textkit-validation.md).
