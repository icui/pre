# Implementation handoff

## Current state

Keep this block current; the log below is append-only history.

- **Last verified step** — None. Planning only; no app code exists.
- **Toolchain** — macOS 27.2.1, Command Line Tools only (no Xcode, by decision), Swift 6.4.2, macOS SDK 27.2. Installed: git (`/usr/bin`), gh 2.103.3 (`/opt/homebrew/bin`), claude 2.1.329 and codex-cli 0.171.0 (`~/.local/bin`).
- **Build** — Swift package modeled on `~/Documents/Popover` (`Package.swift`, root `Info.plist`, `scripts/build-app.sh`, `scripts/install.sh`, `scripts/create-signing-cert.sh`). Commands are not created yet.
- **Identity** — Bundle ID `dev.ccui.pre` and product name pre (both decided), with a `.pre/` workspace folder and a "Pre Local Signing" identity. Display capitalization (`pre.app` or `Pre.app`) is open.
- **Decisions** — SwiftUI app with an AppKit text view; deployment target macOS 26 unless an API needs 27; unsandboxed, self-signed for local builds; user-defined tasks only, no bundled toolchains; terminal pane planned (step 13), scope to be discussed.
- **Open** — Design discussion (next): window layout, panels, visual and interaction design, display capitalization of the name, terminal pane scope; Claude Code's skill discovery via the `.claude/skills` symlink is unconfirmed.
- **Next** — Discuss design with the human before any code: window layout (sidebar, editor, agent panel, Git, task output, terminal), panel placement and visibility, toolbar contents, display capitalization of the name, and terminal pane scope. Record the agreed decisions in PLAN.md and here. Step 1 waits for the human's go-ahead. Once approved, implement step 1 of PLAN.md: create the package with bundle ID `dev.ccui.pre` and Popover-style scripts, and add File › Open Folder with a source-list sidebar. It works when `swift build`, `swift test` and `scripts/build-app.sh` succeed, `codesign -dv build/Pre.app` shows identifier `dev.ccui.pre` and the "Pre Local Signing" authority, and two folders open in separate windows with independent sidebar selection and focus.

## 0 · Planning baseline

**Request** — Plan a native macOS editor and establish a workflow for human-directed agents.

**Changed** — PLAN.md defines eight implementation steps. agent.md contains the working agreement, with AGENTS.md and CLAUDE.md pointing to it. The project skills cover native editing, CLI sessions, source control and build tasks.

**Verification** — The starting workspace was empty. Application implementation and runtime checks begin at step 1.

**Note** — SwiftUI with an AppKit editor is the proposed starting point. Deployment target, product name and packaging are open.

**Next** — Implement step 1 of PLAN.md. Create the macOS app and shared scheme, open a folder from the File menu, and display its files in a native sidebar. Build and launch it, check two independent workspace windows, and append the command, observed results and next instruction here.

## Repository setup

**Request** — Initialize Git and commit the planning baseline.

**Changed** — Initialized the repository on main and prepared the plan, handoff, agent instructions and four skills for the initial commit.

**Verification** — Use `git show --stat HEAD` to inspect the baseline and `git status --short --branch` to check the working tree.

**Note** — This baseline contains project guidance. Application development starts with the native shell.

**Next** — Implement step 1 of PLAN.md and verify folder selection and keyboard focus in two independent windows.

## Planning revision · Tasks model

**Request** — Reframe the build system: like Zed, the user defines the launch and the editor bundles nothing.

**Changed** — PLAN.md step 7 now covers user-defined tasks: workspace `.editor/tasks.json` plus a global file, variables, picker, Run/Rerun Last/Stop, streamed output and generic `path:line:column` links. Manifest detection was removed, and step 8 now refers to a user-defined build task. `.agents/skills/build-tasks/SKILL.md` was rewritten to match.

**Verification** — Documentation only; no app code exists yet.

**Note** — `.editor/` is a placeholder until the product is named. Commands run directly with an argument list unless a task sets `shell: true`. There is no integrated terminal, so task output is read-only and interactive tasks (stdin) are unsupported. Still open from the plan review: Xcode is not installed on this Mac (Command Line Tools only), so the app's own build approach (Xcode project or SwiftPM with a bundling script) is undecided.

**Next** — Decide Xcode or SwiftPM for the app itself, then implement step 1 of PLAN.md and verify folder selection and keyboard focus in two independent windows.

## Planning revision · Review applied

**Request** — Don't install Xcode; build like `~/Documents/Popover`. Put a terminal pane in the plan (scope to be discussed). Apply the review suggestions.

**Changed**
- `PLAN.md` — Added Foundation (SwiftPM and scripts following Popover, `EditorCore` library with Swift Testing, macOS 26 target, unsandboxed self-signed distribution, testability), a native behavior checklist and non-goals. Split into 15 steps: editing, disk sync and highlighting are separate; the process runner comes before Git; read-only Git comes before agents; agents are a fixture-recording spike, then Claude, Codex, and change review with pre-run snapshots. Added a terminal pane step (13) as a placeholder, and Git actions now include hunk staging, discard and branches. The tasks step adds a check that builds this editor.
- `agent.md` (`AGENTS.md`, `CLAUDE.md` symlink to it) — Read Current state first, build and test commands, no Xcode, UI checked in the bundled app, commit only on request, a **Needs human check** handoff field, durable findings go into skills.
- `.agents/skills/process-runner/SKILL.md` — New: login-shell environment capture, argument arrays, streaming, process-group cancellation, fixtures.
- The other four skills now have "Use when" descriptions. `agent-sessions` lists candidate CLI flags. `source-control` adds porcelain v2, `GIT_TERMINAL_PROMPT=0` and `GIT_OPTIONAL_LOCKS=0`. `native-editor` points to the checklist and the bundled-app rule.
- `.claude/skills` — Symlink to `.agents/skills` for Claude Code discovery.
- `HANDOFF.md` — Added the Current state block.

**Verification** — Documentation only. Confirmed `swift --version` 6.4.2 and `xcrun --sdk macosx --show-sdk-version` 27.2 with Command Line Tools only. Read Popover's `Package.swift`, `Info.plist` and `scripts/*.sh`; its Swift Testing tests run with `swift test`. The CLI flags in `agent-sessions` come from `claude --help` and `codex exec --help` only; they have not been run.

**Needs human check** — Whether Claude Code loads skills from `.claude/skills` in this repo.

**Note** — Popover signs with the identity "Popover Local Signing" from its `create-signing-cert.sh`; this project should create its own identity named after the product. Popover targets macOS 26 and links with `-platform_version` set from `Info.plist` and the SDK. The earlier "Repository setup" entry lists commands rather than observed results; follow the observed-result rule from here on.

**Next** — See Current state.

## Planning revision · Bundle identifier

**Request** — Bundle ID is `dev.ccui.pre`. Don't start step 1 yet.

**Changed** — Recorded the identity in `PLAN.md` Foundation and step 1, set the tasks path to `.pre/tasks.json` in `PLAN.md` step 14 and `.agents/skills/build-tasks/SKILL.md`, set `build/Pre.app` in `agent.md`, and updated Current state.

**Verification** — Documentation only.

**Note** — The product name `Pre` is inferred from the bundle ID, not confirmed. Step 1 is on hold at the human's request.

**Next** — See Current state.

## Planning revision · Name confirmed

**Request** — The name is pre. Commit, then discuss design next.

**Changed** — Marked the name as decided in `PLAN.md` and Current state, set Next to the design discussion, and committed the planning documents.

**Verification** — Documentation only. `git status` after the commit.

**Note** — The human wrote the name in lowercase. Whether it displays as `pre` or `Pre` is undecided, so paths written as `Pre.app` may change.

**Next** — See Current state.
