# Temporary items

Scaffolding, prototype choices and developer switches that are in the app now and should be reviewed before anyone other than the developer uses Pre. Add an entry in the same step that adds a temporary item, and remove it when the item goes.

**Keep** means a developer or agent tool to keep, hidden from users. **Remove** and **Hide** mean it should go, or move out of sight, once its condition is met.

## Visible in the app

| Item | Where | Why it exists | Plan |
|---|---|---|---|
| **Prototype** menu › Sidebar Contents (Workspace, Mid-task, Overflow, Minimal) | `Sources/Pre/PreApp.swift` (`PrototypeCommands`), `Sources/EditorCore/SidebarFixtures.swift` | Swap the sidebar for sample rows to check layout, scrolling and selection. Kept from step 1, before real entries existed. | Hide the menu before release; keep the `-PreSidebarFixture` argument for agents. |
| **Prototype** menu › Group Separator (Gap, Line, Gap with Line) | `PreApp.swift`, `SidebarSeparator` in `Sources/Pre/SmartEntrySidebar.swift` (`PreSidebarSeparator`) | Compare separator styles. Gap with Line was chosen and is the default. | Remove the menu item and the unused styles once the human confirms Gap with Line. |
| **Fixture** chat provider (Prototype section of the model button) | `ChatProvider.fixture`, `AgentModelOption.builtInModels` in `Sources/EditorCore/AgentModels.swift`, `FixtureChatAdapter` in `ChatAdapters.swift` | Plays back a scripted reply so chats can be tried without a model. Choose it under Prototype in the chat model picker. | Keep for now (human, 2026-11-25). Revisit once Claude Code and Codex adapters exist (steps 18–19); the adapter stays for tests either way. |

## Launch arguments and defaults (not visible)

Set with `open "build/Pre Dev.app" --args -Key value` or `defaults write dev.ccui.pre.dev Key value` (`dev.ccui.pre` for the installed Pre).

| Key | Where | What it does | Plan |
|---|---|---|---|
| `PreAgentFixturesOnly` (`YES`) | `fixtureGuarded` in `Sources/Pre/ChatsUI.swift`; set by `scripts/open-fixture-app.sh` | Chats run only `fake-*` scripts at absolute paths. Any other Claude, Codex or Antigravity binary resolves to a missing path, so app checks can't reach a real provider. | Keep (agent tool). |
| `PreSidebarFixture` (`midTask`, `overflow`, `minimal`, `workspace`) | `WorkspaceWindow.swift`, `PreApp.swift` | Same as Prototype › Sidebar Contents; used by agents for quick looks. | Keep. |
| `PreIntelligenceFixture` (any name, or `unavailable`) | `Sources/Pre/IntelligenceCoordinator.swift` | Replaces the on-device model with recorded intent and ranking answers, or simulates it being unavailable. | Keep. |
| `PreGHExecutable` (absolute path) | `ghExecutable` in `Sources/Pre/GitHubWorkspace.swift` | Runs this script instead of `gh`, for GitHub checks with `Tests/EditorCoreTests/Fixtures/gh/fake-gh.sh`. | Keep (agent tool). |
| `PreSwipeDebug` | `Sources/Pre/SwipeController.swift` | Logs swipe frames and state. | Keep. |
| `PreSwipeDisabled` | `SwipeController.swift` | Turns sidebar swipes off for scripted runs. | Keep. |
| `PreAnimationScale` | `SwipeController.swift` | Slows or speeds swipe animation for frame-by-frame captures. | Keep. |
| `PreFindDebug` | `Sources/Pre/FindInFilesView.swift` | Logs Find in Files timing and counts. | Keep. |
| `PreSettingsDebug` | `Sources/Pre/FileBuffer.swift` | Logs the editor settings applied to each buffer. | Keep. |
| `PreIntelligenceDebug` | `IntelligenceCoordinator.swift` | Logs on-device model decisions and timing. | Keep. |

## Test-only switches

| Item | Where | Plan |
|---|---|---|
| `fake-claude.sh` (`FAKE_CLAUDE_FIXTURE`, `FAKE_CLAUDE_ARGS_LOG`, `FAKE_CLAUDE_STDIN_LOG`, `FAKE_CLAUDE_DELAY`) | `Tests/EditorCoreTests/Fixtures/AgentSpike/fake-claude.sh` | Keep. Stands in for `claude` in tests and in app checks (`-PreSettingsPath` with `agent.claude.binary` pointing at it) so no real CLI runs. |
| `fake-gh.sh` (state in `/tmp/pre-fake-gh` or `FAKE_GH_DIR`: `auth`, `prs.json`, `review-threads.json`, `reviews`, `create`, `delay`, `logs/<job id>.txt`; logs `args.log`, `body.txt`) | `Tests/EditorCoreTests/Fixtures/gh/fake-gh.sh` | Keep. Stands in for `gh` (auth status, pr list, pr create, run view --log-failed, api graphql reviewThreads) in Pre Dev checks via `-PreGHExecutable`. |
| `PRE_LIVE_AFM3=1` | `Tests/EditorCoreTests/InterfaceIntelligenceTests.swift` | Keep. Opt-in live on-device model benchmark; off by default so tests never depend on the model. |

`Tests/EditorCoreTests/Fixtures/AgentSpike/fake-codex-server.sh` is a synthetic `codex app-server` holding several threads (`wait`, `run` and `crash` in the prompt; `FAKE_CODEX_LAUNCH_LOG`, `FAKE_CODEX_STDIN_LOG`). Keep for offline adapter tests and bundled-app checks.
