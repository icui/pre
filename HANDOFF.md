# Implementation handoff

## Current state

Keep this block current; the log below is append-only history.

- **Last verified step** — None. Planning only; no app code exists.
- **Toolchain** — macOS 27.2.1, Command Line Tools only (no Xcode, by decision), Swift 6.4.2, macOS SDK 27.2. Installed: git (`/usr/bin`), gh 2.103.3 (`/opt/homebrew/bin`), claude 2.1.329 and codex-cli 0.171.0 (`~/.local/bin`).
- **Build** — Swift package modeled on `~/Documents/Popover` (`Package.swift`, root `Info.plist`, `scripts/build-app.sh`, `scripts/install.sh`, `scripts/create-signing-cert.sh`). Commands are not created yet.
- **Identity** — Bundle ID `dev.ccui.pre` and display name Pre (`Pre.app`), with a lowercase `.pre/` workspace folder and a "Pre Local Signing" identity. All decided.
- **Decisions** — SwiftUI app with an AppKit text view; deployment target macOS 26 unless an API needs 27; unsandboxed, self-signed for local builds; user-defined tasks only, no bundled toolchains; terminal pane planned (step 13), scope to be discussed.
- **Design** — Draft in `DESIGN.md`. Decided: native Finder-style source list; always-visible unified input. Leading proposal: three base elements, with no tabs anywhere: a left panel with three pages (Files: unsaved, active, recent; Sessions: live, active, recent chats and terminals; Changes: uncommitted, recent commits) that switches page to follow the focused split; splittable main content where each split shows one item with a header; and the unified input. It supersedes tabs, the agent inspector, the bottom terminal pane and a right-hand Sessions panel. PLAN.md steps 2, 6, 8 and 13 still assume the older layout and need revising once it is agreed.
- **Open** — The open questions in `DESIGN.md` (sidebar pages versus one list, where the agent lives, default autonomy and built-in profiles, parallel-agent isolation, terminal scope); Claude Code's skill discovery via the `.claude/skills` symlink is unconfirmed.
- **Next** — Settle the open details of the three-element layout in `DESIGN.md` (input intent, terminal runs, opening rules, changes, file discovery, page following, narrow windows) and mark agreed items Decided. Then revise PLAN.md steps 2, 6, 8 and 13 to match. Step 1 waits for the human's go-ahead. Once approved, implement step 1 of PLAN.md. It works when `swift build`, `swift test` and `scripts/build-app.sh` succeed, `codesign -dv build/Pre.app` shows identifier `dev.ccui.pre` and the "Pre Local Signing" authority, and two folders open in separate windows with independent sidebar selection and focus.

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

## Planning revision · Display name

**Request** — The display name is "Pre".

**Changed** — Display name set to Pre in `PLAN.md` and Current state, and removed from the open items. The existing `Pre.app` and "Pre Local Signing" references stand.

**Verification** — Documentation only.

**Next** — See Current state (design discussion).

## Design draft

**Request** — Start a design document. The only firm decision is a native macOS Finder-style sidebar on the left. Think from the ground up for agentic work, using VS Code agents, Cursor, Zed and Kiro as references. Goals: minimalist, native macOS look, two-finger trackpad gestures with mouse fallbacks, the most-used items visible without clutter, easy use of different AI tools for different tasks, the human in the loop as a hard line, and flexibility for fast-changing AI.

**Changed** — Added `DESIGN.md`. It covers the window anatomy, a paged sidebar (Files / Changes / History / Threads) with a "Now" strip, a tab model with an item-kind registry, the agent in the right inspector, a hidden-by-default bottom panel, a toolbar activity view in place of a status bar, a gesture table with fallbacks, and the AI model (providers, profiles, threads, runs, change sets, hand-off). It also sets the human-in-the-loop redline, a capability-driven design that adapts to new AI features, a clutter budget, a keyboard map, open questions and the effect on PLAN.md steps. Updated Current state.

**Verification** — Documentation only.

**Note** — Only the left source-list sidebar is Decided. Everything else is a proposal. The product descriptions in §10 come from general knowledge and were not checked against current releases. The ⌘L conflict between Go to Line and "focus composer" is unresolved. Redline rule 3 (human-only commit and push) is enforced only in Pre's UI and by approval-gated profiles, because Pre cannot stop a CLI that has broad permissions from running git itself.

**Next** — See Current state.

## Design revision · Human in the loop is a default

**Request** — Human-in-the-loop is optional for the human, but on by default.

**Changed** — Rewrote `DESIGN.md` §9.4 in three parts:
- §9.4.1: five safeguards, S1–S5 (approve commands, review edits, human-only Git and remote actions, no auto-answers, no bypass flags). All are on by default, and each can be relaxed per thread, profile, workspace or globally.
- §9.4.2: autonomy levels Ask, Edits OK (proposed default), Trusted and a new Full auto, plus a Custom level.
- §9.4.3: a redline the user cannot configure. Only an explicit human action relaxes a safeguard. A repo's `.pre/agents.json` can't raise autonomy without confirmation. The level is always visible, Stop is always available, snapshots are always taken, and going back to a stricter level takes one step.

Also updated the §1 principle, the §7 notification wording, §13 question 7 and the §14 note for steps 8–10.

**Verification** — Documentation only.

**Note** — This supersedes the previous entry's Note: human-only commit and push (now S3) is a default the user can relax, not a fixed rule. `.agents/skills/agent-sessions/SKILL.md` still says "never pass bypass flags by default". That remains correct, but Full auto will need it to allow bypass flags when the user explicitly opts in. Update the skill when step 8 defines the autonomy model.

**Next** — See Current state.

## Design revision · High level only

**Request** — DESIGN.md should be a high-level design. Details wait for the feature implementation.

**Changed** — Rewrote `DESIGN.md` to cover direction and structure only: premise, goals, window layout, interaction principles, AI model, the human-in-the-loop stance (on by default, the human can relax it, with fixed rules for visibility, stopping, reverting and explicit opt-in), how it adapts to change, references, and five open questions. Removed the shortcut map, gesture table, width breakpoints, safeguard and autonomy-level tables, tab-kind list and step mapping. Updated the open items in Current state.

**Verification** — Documentation only.

**Note** — Decide the removed details in each feature's PLAN.md step and record them there and in this file, not in DESIGN.md. The earlier draft (shortcuts, gestures, safeguards S1–S5, autonomy levels Ask/Edits OK/Trusted/Full auto) is in this log's previous entries if useful as a starting point.

**Next** — See Current state.

## Design review suggestions

**Request** — Record design suggestions while preserving the original draft.

**Changed** — Appended “Suggestions for discussion” to DESIGN.md. The suggestions cover navigation, delegation, review, parallel runs and terminal scope.

**Verification** — Read the appended section and checked the boundary with the original five open questions.

**Needs human check** — Choose which proposals to adopt. The walkthrough awaits a prototype.

**Note** — All suggestions are provisional, including alternatives to previously decided items.

**Next** — Review the suggestions in DESIGN.md with the human and mark only the choices they accept as decided.

## File navigation proposal

**Request** — Explore replacing file tabs with Recents and optional pins while retaining tabs for terminal sessions.

**Changed** — Appended “Try Recents and Pins for files” to DESIGN.md with switching, dirty-buffer handling and a walkthrough.

**Verification** — Checked the new heading with `rg -n 'Try Recents and Pins' DESIGN.md` and formatting with `git diff --check`.

**Needs human check** — Try the file-switching walkthrough once a prototype exists.

**Note** — This is an alternative to the existing file-tab proposal. Step 2 still describes tabs pending a decision.

**Next** — Review the Recents and Pins proposal in DESIGN.md with the human and update step 2 if adopted.

## Shared Threads list proposal

**Request** — Consider grouping chats and terminals into active and recent sessions.

**Changed** — Appended the shared list, state transitions, selection behavior and prototype check to DESIGN.md.

**Verification** — Located the appended heading and ran `git diff --check`.

**Needs human check** — Try switching between two shells and an approval in the proposed list once prototyped.

**Note** — Terminal output retention and the need for terminal tabs remain open.

**Next** — Review the shared Threads list alongside Recents and Pins and record the choices the human accepts.

## Active and Recent workspace tabs proposal

**Request** — Explore tabs covering files, chats and terminals in two sections.

**Changed** — Appended shared tab membership, selection and terminal lifecycle behavior to DESIGN.md.

**Verification** — Located the appended heading and ran `git diff --check`.

**Needs human check** — Try the mixed file, build and approval workflow in a prototype.

**Note** — Vertical tab placement is a suggestion. Horizontal tabs and terminal suspension remain open.

**Next** — Discuss the Active and Recent tab list and settle how tabs should appear before revising the plan.

## Design revision · Three base elements

**Request** — Define three base UI elements: panels (Files, Sessions), splittable main content (editor, diff, chat, terminal), and an always-visible unified input for everything except code editing. No tabs. Files panel lists unsaved, active and recent files. Sessions panel lists chats, terminals and changes: live items on top, recently closed or committed below.

**Changed** — `DESIGN.md` Window layout rewritten around the three elements, with a Supersedes note and an Open details list. Open questions and the Suggestions preamble updated to match.

**Verification** — Documentation only; no app code exists yet.

**Note** — Marked Proposed (leading direction). The unified input is kept separate from existing terminals. Short commands from the input show their result next to it; stateful ones open a new terminal. Existing terminals are typed into directly. How the input knows the intent is deferred. The input stays always visible (Decided); a Cmd-press popup was considered and set aside. Later revisions: Files and Sessions as separate left and right panels was replaced by tabs for chats and terminals in main content, with changes on a second page of the Files panel and no Sessions panel. Then Sessions returned as a third page of the left panel (overview plus recently closed), with badges on the page switcher. Finally tabs were removed entirely: the Sessions page is organized like the Files page (live, active, recent) and the panel follows focus.

**Next** — Settle the open details of the three-element layout in `DESIGN.md`, then revise PLAN.md steps 2, 8 and 13 to match.
