# Implementation handoff archive

Entries from the planning baseline through step 2e, moved out of HANDOFF.md on 2026-11-22 to keep it short. Append-only history; read only when you need it.

## Current state as of 2026-11-22 (before the split)

Keep this block current; the log below is append-only history.

- **Last verified step** — Step 4 (Swift and JSON highlighting), verified in the signed app on 2026-11-22. Committed as `cde065b`. The extensibility review below identifies a planning gap for custom languages.
- **Previous step** — Step 3 (disk sync), 2026-11-22, not committed. Files keep their encoding and line endings byte for byte (`TextFile`); an FSEvents `FolderWatcher` keeps explorers, sidebar entries, views and buffers in step with create, delete and rename; open buffers reload silently when clean and show a banner (Use Disk Version, undoable / Keep Mine, disk version copied to `~/Library/Application Support/Pre/Recovered`) when dirty, and any save over an unseen disk version copies it there first. Step 2 (2a–2e) and step 1 are complete pending their human checks.
- **Disk sync** — Encodings: UTF-8 (±BOM), UTF-16 LE/BE, UTF-32 LE/BE (BOM). Watcher: `FolderWatcher` → `WorkspaceWindowModel.diskChanged(_:)`; integrations need no call, since everything goes through the filesystem. See the Step 3 log entry.
- **Pane title bars** — Drag an open pane by its header onto another pane to split or replace it. Verified a side-by-side pair becoming stacked in the signed app.
- **Interaction fixes after 2b** — Repeated sidebar drags, dropping after closing all views, clicking after a drag and the editor-to-sidebar cursor transition verified in the bundle. Physical trackpad swipe after a drop remains a human check.
- **Drop highlight shape** — The light-blue drop highlight on a view uses the card's 14 pt corner radius (`PopupMetrics.cornerRadius`): a replace highlight rounds all four corners, a split half rounds only the two corners it shares with the view (`UnevenRoundedRectangle` in `ViewLeaf.dropHighlight`). Verified in the bundle, 2026-11-22.
- **Own-view drop** — Dragging an entry over the view that already shows it highlights the whole view as one zone (`DropZone.zone(dragging:over:in:at:size:)`); dropping only focuses it. Verified in the bundle.
- **Unified input box in the title bar** — Moved from the bottom of the sidebar to the center of the main area's title bar (2026-11-22, human's decision), with Go › Search, Create, Run… (⌘K) to focus it from anywhere and Esc to clear it and return focus. While idle it shows just the folder name centered (no icon) in place of the window title (VS Code style); the left title is hidden. Clicking anywhere outside the box ends editing and keeps the text. The sidebar now holds only smart entries. Verified in the bundle; see the log entries.
- **Keyboard focus in views (prep for Just type)** — A view's focus ring now means "keys go here": it shows on the focused view whenever the keyboard focus is inside it, with a single view too, and Esc in a view (editor, explorer, Home) or the sidebar gives the keys back to the window, removing the ring; anywhere in the sidebar or main area, Esc first closes an open popup (`WorkspaceWindowModel.escape()`). `layout.focusedView` is unchanged, so ⌘S, ⌘W and Open to the Side still target that view after Esc. Just type itself (DESIGN.md §5, PLAN step 5) is not built. Verified in the bundle, 2026-11-22.
- **Blank clicks clear keyboard focus** — Empty sidebar space, the main canvas and Home background, and the title-bar drag strip now use the Escape action. An open popup closes first. The unified input box keeps its text on outside clicks. Verified in the signed bundle on 2026-11-22.
- **Open icon** — A sidebar entry showing in a view has its icon filled (`.symbolVariant(.fill)`, e.g. `doc.text.fill`), so it's clear a right swipe won't open a popup. Every `SmartEntry.Kind.symbolName` that can show in a view needs a `.fill` variant; Changes is now `plusminus.circle` and Diff `rectangle.split.2x1` for that reason. A leading dot was tried first and dropped, because it clashed with the selection highlight. Verified in the bundle, 2026-11-22.
- **Title bar** — Folder and Home windows keep the visible compact title bar with a seamless `.underPageBackgroundColor` canvas extending behind the main-area title bar (`.background(Color(nsColor: .underPageBackgroundColor).ignoresSafeArea(edges: .top))` while keeping `mainAreaFrame` below the title bar). The sidebar adds `.safeAreaPadding(.top, 6)` and `MainAreaTree.innerArea` uses a 6 pt top inset (10 pt sides/bottom) so the first sidebar entry pill and top view card align at `y = 46.0 pt`. Avoid `.navigationDocument(url)` on `NavigationSplitView` with `.windowToolbarStyle(.unifiedCompact)` (it scrambles toolbar alignment on macOS 27); `WorkspaceWindowModel` sets `NSWindow.representedURL` directly instead. The dark card fill uses a 4.5% white blend.
- **Proxy icon flash** — Collapsing the sidebar briefly showed the blue folder proxy icon sliding left with the title (macOS 26+ shows it while the title is hovered, and the title slides under the pointer on the toggle). `WorkspaceWindowModel.columnVisibility` now hides `standardWindowButton(.documentIconButton)` for 0.6 s on every change. Built and toggled with ⌃⌘S in the bundle (toggle still works); the flash itself could not be captured by script, so whether it is gone **needs a human check** with a folder open, clicking the toggle.
- **Popup swipe** — The native sidebar List and the popup animation share SmartEntryRow for icon, title, detail and badge layout. The native List owns selection and keyboard navigation. The popup label uses neutral selection colors.
- **Pane appearance** — Home, editors and popups use adaptive neutral surfaces on the system under-page background, with subtle pane shadows. Split and close animations use the 200 ms spring.
- **Split rewrite** — All panes now share the popup card. A flat rendering surface animates stable view IDs into their split-tree rectangles. Nested close focuses its sibling. Verified in the signed app and with 72 tests.
- **Skills** — Aligned with DESIGN.md version 1 and step 2 on 2026-11-21; AFM3 findings now live in `.agents/skills/interface-intelligence`.
- **Toolchain** — macOS 27.2.1, Command Line Tools only (no Xcode, by decision), Swift 6.4.2, macOS SDK 27.2. Installed: git (`/usr/bin`), gh 2.103.3 (`/opt/homebrew/bin`), claude 2.1.329 and codex-cli 0.171.0 (`~/.local/bin`).
- **Build** — `swift build`, `scripts/test.sh` (not bare `swift test`), `scripts/build-app.sh` (signs `build/Pre.app` with "Pre Local Signing"; `codesign -dvv` shows `Authority=Pre Local Signing`), `scripts/install.sh`. See AGENTS.md for fixture launch, folder opening and screenshot commands. Deployment target stays macOS 26 (`LSMinimumSystemVersion` 26.0); see AFM3.
- **AFM3** — Checked against the 27.2 SDK and on this Mac. `SystemLanguageModel.default` (macOS 26+) is the only entry point. The size isn't chosen by the app: `variant` (macOS 27+, read-only) reports `.core3` ("AFM 3 Core") or `.coreAdvanced3` ("AFM 3 Core Advanced"), and this Mac reports Core Advanced, available, with an 8192-token `contextSize` and tool calling and guided generation but not `reasoning`. On macOS 26, `contextSize` is 4096. Plan: keep macOS 26 and gate variant-dependent behavior with `#available(macOS 27, *)`. `PrivateCloudComputeLanguageModel` (macOS 27+) also exists, but it is off-device and out of scope.
- **Windows and folders** — `WindowGroup(for: URL.self)`: the scene value is the window's **main folder**, which owns Git, `.pre/`, tasks and the default working directory. Any number of **reference folders** (browse and edit only) are saved in the main folder's `.pre/references.json`. With no folder, **Home** is pinned; after that it's an unpinned entry opened from Go › Home (⇧⌘H). File › Open Folder… (⌘O) sets the main folder or opens a new window; Add Reference Folder… (⌥⌘O) adds to this window. Make Main Folder (swapping a reference and the main folder) is deferred. `.pre/` is hidden in the explorer and writes its own `.pre/.gitignore` (`*`) unless `PreKeepDotPreOutOfGit` is false (the Settings switch comes in step 16). Model: `EditorCore/WindowFolders.swift`; window state: `WorkspaceWindowModel`; app-wide only Open Recent (`WorkspaceRegistry`).
- **Identity** — Bundle ID `dev.ccui.pre` and display name Pre (`Pre.app`), with a lowercase `.pre/` workspace folder and a "Pre Local Signing" identity. All decided.
- **Decisions** — SwiftUI app with an AppKit text view; deployment target macOS 26 unless an API needs 27 (`FoundationModels` `SystemLanguageModel` is available on macOS 26.0+, with newer capabilities on 27.0+); unsandboxed, self-signed for local builds; user-defined tasks only, no bundled toolchains; terminal pane planned (step 14), scope to be discussed.
- **Design** — `DESIGN.md` version 1 is decided (2026-11-21) and `PLAN.md` is aligned with it (16 MVP steps plus step 17, Worktrees). One sidebar plus the main area; status bar and top toolbar deferred. The sidebar holds only rounded-rectangle smart entries (Finder macOS 27 style) and a unified input box at the bottom. Anything that opens in the main area is a smart entry. Click opens as a view at the remembered location; drag into the main area replaces (center) or splits (top/left/right/bottom) and is remembered; swipe right opens a popup (transform animation); swipe left closes (slide), hides persistent entries and skips recently closed. Persistent entries: Projects, Changes, active chats, terminal sessions, running builds, all also in the menu bar and restorable from the input box. Non-persistent entries (recently closed, recently edited/changed files, past chats, commits) are ordered by a curated algorithm with an optional AFM3 boost. The unified input box opens an anchored popover sheet with two layers: instant deterministic matches (search, create, run commands with no model) and Just type (AFM3, 3B or 20B, intent preview in the popover sheet, acting only after user confirmation, and omitted when the model is unavailable). Each entry type has a default first-open location. A left swipe asks for confirmation on live work (unsaved file, running terminal or build) but closes an idle terminal directly and collapses immediately; ⌘Z undoes it. Persistent entries sit at the top in a stable order; a divider between them and non-persistent entries is negotiable.
- **Product direction** — AI-assisted planning, project management and review share priority. Carry the agreed goal from plan to run, then use review evidence to update project progress. Exercise the mid-task walkthrough in PLAN.md at the first layout prototype.
- **Open** — The open questions in `DESIGN.md` (AFM3 size, now answered: the system picks the variant, see AFM3; status bar and toolbar, default first-open location per entry type, close confirmation options and undo window, persistent entry order, workspace switching, unified input popover layout and Just type confirmation UI, menu bar placement (Go menu with ⌘1… proposed in step 1b), popups, narrow windows, terminal archive, autonomy, parallel agents, terminal scope). Claude Code's skill discovery via the `.claude/skills` symlink is confirmed (2026-11-21).
- **Priorities** — Workspaces (saved layouts) dropped on 2026-11-21: not useful enough. Worktrees replace them as PLAN step 17, low priority, scope to be agreed. Carried forward from Workspaces: split proportions are kept only for the session; saving them in `.pre/main-area.json` has no step yet.
- **Popup sidebar appearance** — The row remains visible (commit `d9e2af2`). Popup mode highlights its entry in system gray, with a 140 ms ease-in-out transition. Review fixes on `refactor/shared-popup-container` prevent unselected rows from flashing accent blue when swiped right, block sidebar arrow/type-select keys while a popup is open, route `Go` menu items cleanly through `WorkspaceWindowModel.open`, interpolate scrim/shadow and carry release velocity/haptics on pane-title swipes, guard `mainAreaFrame` against `CGRect.null`, and handle offscreen/collapsed-sidebar dismissal and popup lifecycle races.
- **Popup gesture routing, placement & dragging** — Merged to `main` (`db9df9c`), with popup-title dragging uncommitted above `e39f53e`. Sidebar-only entries open with a right swipe; the popup header and any point outside it expand right and minimize left; a pane header moves left into a popup. Placement is mirrored (`PopupPlacement.Edge`): right-swiping a sidebar entry anchors the top-left corner just right of the pointer (`edge: .leading`, at `row.midY`), while left-swiping a pane title bar anchors the top-right corner just left of the pointer (`edge: .trailing`, at the pane title bar's vertical center). When the sidebar is visible, `PopupPlacement.bounds(forMainArea:sidebarIconTrailingEdge:)` keeps the left sidebar icon column uncovered for both swipe directions. Popup title bars are draggable like view title bars: starting a drag fades the popup and scrim behind the main area (`zIndex` `-1`/`-2` while keeping the `NSDraggingSource` mounted) so every split/replace/empty-area drop zone underneath is reachable, docking on drop or restoring on cancel. Views also have a Minimize (`−`) button left of Close (`×`) that shrinks the view directly into its sidebar row without closing its buffer or prompting. Confirm physical trackpad feel.
- **Popup open snap (Projects)** — Fixed 2026-11-22, not committed: on release the explorer rows ended ~0.25 pt per row apart and snapped when the spring settled. Card content is now never scaled above 1 (it stays centered while the surface overshoots), and the popup card is laid out every animation frame (`PopupMotion`). No animation overshoots any more (human's decision): all springs use bounce 0, `Motion.release` caps its velocity at 2π / duration, the popup stops at its open size however far the fingers go, and the sidebar toggle uses `.smooth`. Verified with recorded frame diffs in the bundle; see the log entries.
- **Next** — Begin PLAN.md step 5 from DESIGN.md §5 and the existing title-bar input. Implement the first deterministic file match so typing a filename and choosing the result opens that file in the signed app.

## 0 · Plannin g baseline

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

## Design revision · Smart sidebar on on-device AI

**Request** — Rethink the whole design. Make Apple Intelligence's 20B model the minimum requirement and build the UI as a smart system on it: one sidebar with fixed and smart entries and an input at the bottom; content opens as a popup, a replacement or a split, chosen by the model and adjustable by hand; Files, Changes and Sessions become clickable entries; Unsaved, active chats and running terminals always shown; the rest is a smart list.

**Changed** — `DESIGN.md` rewritten: System requirement, the new Window layout (sidebar, main area placements, input), a new Intelligence section (decisions, fallbacks and rules), the AI model split into interface intelligence and coding agents, updated open questions, and a review of the smart sidebar. The suggestions tied to the old layout (tabs, pages, recents and pins) were removed; they remain in git at `67246a4`.

**Verification** — Documentation only; no app code exists.

**Note** — The 20B model's details (macOS release, API, context size, latency, eligible Macs) were not verified in this session; confirm them before changing the deployment target. Design rule: the model never blocks UI (precomputed, with fallback), never answers approvals, and must be replaceable by a fixture model in tests.

**Next** — Same as Current state Next.

## Design revision · Input as an entry

**Request** — Make the input another sidebar entry that opens as a popup or persists in the main area, and document the remaining review thoughts.

**Changed** — `DESIGN.md`: the Input section now describes the popup and persistent placements, targeting the focused view, kept drafts and the reversal of the earlier "always visible" decision. The diagram and sidebar list were updated, an Input defaults open question was added, and the review gained notes on discoverability, follow-up friction, targeting, space, fixed rules as the floor, feedback data and model cost.

**Verification** — Documentation only.

**Note** — The earlier Decided "input always visible" is now reversed (Proposed). Recommended default: new windows start with the persistent input docked.

**Next** — Same as Current state Next.

## Design revision · Smart entries and open modes

**Request** — Call everything in the sidebar a smart entry. Make click behaviour consistent: each entry has an open mode with recommended defaults (files open next to the sidebar in the top section), configurable per entry with no configuration button, by remembering the last mode used (for example `.gitignore` as a popup).

**Changed** — `DESIGN.md`: the sidebar groups are fixed entries, live sections and Suggested (formerly the smart list), all smart entries. The main area has regions (a top section of side-by-side regions and a bottom strip). New Open modes: popup, replace into a region, split beside one, a default table by kind, per-entry last-mode memory keyed by path or session ID in `.pre/`, and "Open as Default" to reset. Placement was removed from the model's decisions, and the review and open questions were updated. `PLAN.md` step 2 became "Editing and open modes", with `EditorCore` tests and an in-app `.gitignore` check.

**Verification** — Documentation only.

**Note** — Decided: the on-device model does not choose where entries open. Open question: whether a one-off peek opened with a modifier should overwrite the remembered mode.

**Next** — Same as Current state Next.

## Design revision · Single click, terminals without history

**Request** — Files open by single click, so there is no Space-click. Stop keeping historic terminal sessions: always show running terminals as smart entries, and drop terminals from the Sessions list.

**Changed** — `DESIGN.md`: single click opens in the remembered mode, with modifier-clicks as the only override and Space removed. Sessions now lists chats only. Terminals is the only home for terminals. A new Terminal lifetime section: a shell the user ends disappears at once; a command that ends on its own stays as Exited (with exit code, output and Rerun) until closed; nothing is restored on relaunch. Terminal entries can remember an open mode per command. The AI model, review and open questions were updated (exited-terminal auto-close, renaming Sessions).

**Verification** — Documentation only.

**Note** — Superseded below: past terminals are archived. PLAN.md step 13 (terminal) and step 14 (task output) should follow this lifetime when they are revised.

**Next** — Same as Current state Next.

## Design revision · Terminal archive

**Request** — Past terminal sessions are still saved, but not in an everyday location, for example reached from the command bar. Details later.

**Changed** — `DESIGN.md`: Terminal lifetime now sends ended terminals to an archive reached from the input, not the sidebar; relaunch moves them there. The review notes size and secret-in-output concerns. The open question now covers what is saved, retention, search and reopening.

**Verification** — Documentation only.

**Note** — Archive details are deliberately undecided; don't design them without the human.

**Next** — Same as Current state Next.

## Design version 1 · Smart entries and unified input box

**Request** — Document the finalized high-level design, version 1: one sidebar and the main area; a sidebar of smart entries plus a bottom unified input box; click, drag, swipe right and swipe left behaviors; persistent and non-persistent entries; AFM3 for Just type and as an optional ranking boost only.

**Changed** — `DESIGN.md` rewritten around version 1 and marked Decided: window layout, sidebar, smart entry interactions, persistent and non-persistent entries, unified input box and the main area. The system requirement became an On-device model section (AFM3, size 3B or 20B proposed). Intelligence, Interaction, AI model, References, Open questions and the review were updated to match. Terminal lifetime, the delegation and overlapping-edit reviews are carried over as Proposed.

**Verification** — Documentation only.

**Note** — The uncommitted open-mode draft (fixed sections, Suggested, popup/replace/split modes, modifier-clicks) is replaced, not kept in git. Interpretations to confirm with the human: a left swipe closes the entry's view as well as removing the entry; "system menu" means the menu bar; Just type opens in the main area. Status bar and toolbar are deferred by the human; don't design them unprompted.

**Next** — Same as Current state Next.

## Design version 1 · Answers on opening, closing and workspaces

**Request** — Confirm the three assumptions (left swipe also closes the view, system menu is the menu bar, Just type opens in the main area) and settle: default first-open location per entry type; left swipe confirms on running or unsaved entries but kills an idle terminal; a right swipe right after a left swipe undoes it when the pointer hasn't moved or on blank sidebar area; no visual separation, persistent entries at the top; a workspace saves only the main-area layout; Just type hidden without the model.

**Changed** — `DESIGN.md`: smart entry interactions (first open, close confirmation, undo), persistent and non-persistent entries (order, no separators, workspace scope, Just type hidden), On-device model, Intelligence table, Interaction, Open questions 3–8 narrowed, review bullets on undo, the invisible boundary and Just type disappearing. Sketch no longer shows a gap between the two kinds of entry.

**Verification** — Documentation only.

**Note** — "Black sidebar area" in the request was read as blank sidebar area. With the pointer unmoved, a right swipe after a left swipe is always undo, even though another row has slid under the pointer; added ⌘Z as the keyboard equivalent. The per-type default locations are left to each type's PLAN.md step.

**Next** — Same as Current state Next.

## Design version 1 · Addressing the undo and boundary risks

**Request** — Update the design to address the two review risks, staying high level.

**Changed** — `DESIGN.md`: a closed entry leaves a placeholder and the rows below hold still while undo is pending, so a right swipe under the unmoved pointer is always an undo. Persistent entries keep a fixed order by kind, and live entries join at their kind's place, so the top block is learnable without a divider; only non-persistent entries reorder. When the model is off, the input box explains why Just type is missing. Review bullets and open questions 4 and 5 adjusted.

**Verification** — Documentation only.

**Note** — These are design responses, not yet confirmed by the human; details (timings, the kind order) belong to the PLAN.md steps.

**Next** — Same as Current state Next.

## Design version 1 · Trimmed risk responses

**Request** — A divider between persistent and non-persistent entries is negotiable; the risk responses were too detailed.

**Changed** — `DESIGN.md`: the close, undo and ordering rules are cut to one line each; the divider is marked Negotiable and added to open question 5; review bullets shortened.

**Verification** — Documentation only.\n
**Note** — Keep DESIGN.md at the level of direction and principles; push specifics (timings, kind order, placeholder visuals) to the PLAN.md steps.

**Next** — Same as Current state Next.

## Design version 1 · Merge Just type into unified input box popover sheet

**Request** — Merge Just type into the popover sheet from the unified input box.

**Changed** — `DESIGN.md`: removed `Just type` as a persistent sidebar smart entry and main-area view. Updated the unified input box (§5), premise, on-device model, window sketch, persistent entries, intelligence table, AI model, open question 7 and review so that typing in the unified input box opens an anchored popover sheet combining instant deterministic matches with the AFM3-powered `Just type` intent preview and confirmation (omitted when the model is unavailable). Updated Current state in `HANDOFF.md`.

**Verification** — Documentation only. Checked `DESIGN.md` and `HANDOFF.md` for remaining references to `Just type` as a separate sidebar entry.

**Next** — Same as Current state Next.

## Planning revision · Align PLAN.md with DESIGN.md version 1

**Request** — Update `PLAN.md` to reflect the new design.

**Changed** — Rewrote `PLAN.md` to match `DESIGN.md` version 1 (16 steps):
- **Foundation & Checklist**: Added the `FoundationModels` interface-intelligence architecture (`EditorCore` protocol, curated algorithm, AFM3 and fixture model), smart-entry sidebar, unified input box with anchored popover sheet, main-area split/popup container, and trackpad gestures with menu/keyboard equivalents. Noted from the local macOS 27.2 SDK (`FoundationModels.swiftinterface`) that `SystemLanguageModel` is available on macOS 26.0+ with newer APIs on 27.0+.
- **Step 1 (Native shell and smart-entry sidebar)**: Builds the two-part window layout (smart-entry sidebar with `Projects`, `Workspaces`, recent files and bottom unified input box, plus the main area and menu bar persistent entries).
- **Step 2 (Editing, placements and entry gestures)**: Replaces modifier-click open modes with default first-open location per entry kind, drag-to-split/replace drop zones, per-entry location memory in `.pre/`, `Workspaces` layout save/restore, swipe-right popups, and swipe-left close/hide with confirmation on live work and right-swipe/⌘Z undo.
- **Step 5 (Unified input box and interface intelligence)**: New step in `EditorCore` and UI for the curated ranking algorithm, deterministic input-box search/create/command matching, the anchored popover sheet with AFM3 `Just type` intent preview and confirmation, fixture-model tests, and model-unavailable fallback.
- **Steps 7–16**: Updated Git (`Changes` and commit smart entries), Agents (active and past chat smart entries, run review with pre-run snapshots and three-way overlap resolution), Terminal (persistent terminal-session entries, exited state and searchable archive), Tasks (running-build smart entries and unified input integration), and End-to-end polish (wide and half-width layout walkthrough with the on-device model on and off).

**Verification** — Documentation and SDK check (`xcrun --sdk macosx --show-sdk-path` confirmed `FoundationModels.framework` in the macOS 27.2 SDK with `@available(macOS 26.0, *)` on `SystemLanguageModel` and `@available(macOS 27.0, *)` on newer capabilities).

**Next** — See Current state.


## Review experience direction

**Request** — Adopt the three agreed design priorities and emphasize review.

**Changed** — DESIGN.md makes review central, preserves the editing position across interruptions, and defines the first-use interaction path. PLAN.md adds an early mid-task walkthrough and acceptance checks in steps 5, 12 and 15.

**Verification** — Checked the revised Markdown with `git diff --check` and reviewed the affected plan rows.

**Needs human check** — Try the first walkthrough when a prototype exists. Observe whether someone can explain the change and build result and resume at their original passage unaided.

**Note** — The walkthrough can use a sketch before agent and build integration exists.

**Next** — On approval to start step 1, use the mid-task scenario in PLAN.md for the first layout walkthrough and record where the reviewer loses context, then continue the native shell milestone in Current state.

## Planning and project management direction

**Request** — Give AI planning and project management the same emphasis as review.

**Changed** — DESIGN.md connects the agreed goal, priorities, blockers and review decision. PLAN.md applies this direction to the prototype and the acceptance checks in steps 9 and 16.

**Verification** — Reviewed the revised prototype and milestone rows and ran `git diff --check`.

**Needs human check** — In the prototype, return to a project, identify a blocker, revise the next step and judge its result against the agreed goal.

**Note** — Project management is scoped here to work within a project across sessions. Its presentation remains open.

**Next** — Once step 1 is approved, use the revised prototype walkthrough in PLAN.md to check that someone can find the current priority and connect a review decision back to the plan, then proceed with the shell milestone.

## Step 1a · Window and sidebar structure, overflow scroll

**Request** — Start implementation. The first step is the base sidebar and window structure, confirming its appearance with overflow scrolling considered.

**Changed**
- Package and scripts modeled on Popover: `Package.swift` (executable `Pre`, library `EditorCore`, `EditorCoreTests`), `Info.plist` (`dev.ccui.pre`, macOS 26.0), `.gitignore`, `scripts/create-signing-cert.sh`, `scripts/build-app.sh`, `scripts/install.sh` (passes extra args to the app). Added `scripts/capture-window.sh` and `scripts/scroll-sidebar.swift` to look at the UI.
- `Sources/EditorCore/SmartEntry.swift`: smart entry model (kind, title, detail, badge, persistent flag). `SidebarList.swift`: persistent entries first in a stable order, then non-persistent; hiding keeps a persistent entry's slot and dismisses a non-persistent one. `SidebarFixtures.swift`: `midTask` (the DESIGN.md sketch), `overflow` (+41 rows, including a very long name), `minimal`.
- `Sources/Pre`: `PreApp.swift` (WindowGroup, 1100×720, a Prototype menu to switch fixtures), `WorkspaceWindow.swift` (`NavigationSplitView`: sidebar 200–360 pt wide, main area), `SmartEntrySidebar.swift` (source-list `List` in two sections with no headers, rows with SF Symbol, single-line title truncated in the middle, inline detail only for terminals and commits, the rest in a tooltip, and trailing badges with VoiceOver text), `UnifiedInputBox.swift` (pinned with `.safeAreaBar(edge: .bottom)`, opaque rounded box, Esc clears), `MainArea.swift` (placeholder for the selected entry).
- `agent.md` has the exact commands. `.agents/skills/native-editor/SKILL.md` records the `@State` macro limitation and the overflow technique.

**Verification**
- `swift build`: Build complete. `swift test`: 5 tests in `SidebarListTests` passed.
- `scripts/create-signing-cert.sh` created "Pre Local Signing"; `scripts/build-app.sh` signed with it; `codesign -dv build/Pre.app` shows `Identifier=dev.ccui.pre`.
- Launched `build/Pre.app` with `-PreSidebarFixture midTask` and `overflow` and captured it with `scripts/capture-window.sh` (dark appearance). Observed: the list starts at Projects; a gap separates the six persistent rows from the recent rows; at overflow, rows scroll under the input box behind a hard edge divider and the box stays legible; after `swift scripts/scroll-sidebar.swift -300`, the last row (long name middle-truncated, unsaved dot) sits fully above the box, and rows scrolled past the top fade under the title bar like Finder.
- Before `.scrollEdgeEffectStyle(.hard, for: .bottom)` and the opaque box, row text showed through the box; fixed and re-captured.

**Needs human check** — Light mode and Increase Contrast appearance; trackpad scroll feel and the bottom edge while scrolling; arrow-key selection in the sidebar, then Tab into the input box; a narrow sidebar (drag to 200 pt) with long names; whether the gap between persistent and recent rows reads as enough of a divider (DESIGN.md calls this negotiable). Once, the first launch opened with the list already scrolled about five rows down; it did not recur after clearing `~/Library/Saved Application State/dev.ccui.pre.savedState`. Watch for it.

**Note** — `@State` cannot be used (SwiftUI macro plugin missing from the Command Line Tools); window state is in `WorkspaceWindowModel` (`@StateObject`). The sidebar is still fed by fixtures through `@AppStorage("PreSidebarFixture")`, shared by all windows; replace it with per-window workspace sources when folders open. Badge styles, the row icons and the input box styling are first drafts. No menus beyond the default ones and Prototype yet.

**Next** — See Current state.

## Step 1a · Thinner title bar

**Request** — Make the title bar thinner, about the height of Zed's.

**Changed** — `Sources/Pre/PreApp.swift`: `.windowToolbarStyle(.unifiedCompact)` on the workspace `WindowGroup`.

**Verification** — `scripts/build-app.sh`, launched with `-PreSidebarFixture overflow`, `scripts/capture-window.sh`. The title bar measured about 40 pt (it was about 52 pt). The traffic lights, sidebar toggle and title move up, and the sidebar rows start just below. Zed's bar in the human's screenshot is about 35 pt.

**Needs human check** — Whether 40 pt is thin enough. Going lower means hiding the system title bar and drawing a custom one (`.windowStyle(.hiddenTitleBar)`), which repositions the traffic lights and the sidebar toggle manually.

**Next** — See Current state.

## Step 1a · Flat sidebar toggle

**Request** — The sidebar toggle looks inconsistent with the other elements. Make it larger, with a flatter background that shows only when active.

**Changed** — `Sources/Pre/SidebarToggleButton.swift` (new): an 18 pt `sidebar.left` icon in a 32×28 pt borderless button, `FlatToolbarButtonStyle` (no fill at rest, `.fill.tertiary` rounded rectangle on hover, `.fill.secondary` while pressed), help and VoiceOver text "Show/Hide Sidebar". `WorkspaceWindow.swift`: `.toolbar(removing: .sidebarToggle)` and the button as a `.primaryAction` item on the sidebar column with `.sharedBackgroundVisibility(.hidden)` to drop the Liquid Glass capsule. Added `scripts/pointer.swift` (move or click at a window-relative point).

**Verification** — `scripts/build-app.sh`, then captures with `scripts/capture-window.sh`. At rest the icon sits flat beside the traffic lights. Hovering at (103, 20) shows the flat rounded rectangle. Clicking collapses the sidebar, leaving a single toggle in the same place with the title beside it. Clicking again restores it. The `osascript` keystroke ⌃⌘S (View › Toggle Sidebar) also collapses it.

**Needs human check** — The pressed state, light mode, and whether "active" should also mean a highlighted look while the sidebar is shown (currently it means only hover or press).

**Note** — A toolbar item on the sidebar column stays visible when the sidebar collapses. Adding a second item to the detail column produced two toggles, so there is only one.

**Next** — See Current state.

## Step 1a · Toggle aligned right when expanded

**Request** — While the sidebar is expanded, align the toggle button to the right.

**Changed** — `Sources/Pre/WorkspaceWindow.swift`: while `columnVisibility != .detailOnly`, the sidebar column's toolbar adds `ToolbarSpacer(.flexible, placement: .primaryAction)` before the toggle.

**Verification** — `scripts/build-app.sh`, launch, `scripts/capture-window.sh`. The relaunch restored the collapsed sidebar, with the toggle beside the traffic lights and the title next to it. After `swift scripts/pointer.swift click 103 20`, the sidebar expanded and the toggle sat at the sidebar's trailing edge (about x = 198 pt), with "Pre" at the start of the main area.

**Needs human check** — Whether the toggle moves smoothly while the sidebar animates, and how it behaves while dragging the sidebar width.

**Note** — SwiftUI restores the sidebar's collapsed state across launches (window restoration).

**Next** — See Current state.

## Step 1a · Toggle collapse animation

**Request** — Expanding slides the toggle correctly, but collapsing makes it jump left.

**Changed** — `Sources/Pre/WorkspaceWindow.swift`: the flexible `ToolbarSpacer` is now always present instead of only while expanded. Removing it at the start of the collapse moved the button before the sidebar finished sliding. With the sidebar collapsed, the spacer has no room, so the button still sits beside the traffic lights.

**Verification** — `scripts/build-app.sh`, captures after ⌃⌘S and a pointer click at (217, 20). Expanded: the toggle is at the sidebar's trailing edge. Collapsed: it is beside the traffic lights with the title next to it. Mid-animation frames could not be captured (the capture lands before the click is handled), so the motion itself was not observed.

**Needs human check** — Collapse the sidebar and confirm the toggle slides left with the sidebar edge instead of jumping.

**Next** — See Current state.

## Step 1a · Separator between persistent and non-persistent entries

**Request** — Try a visual separator between persistent and dynamic entries and recommend one.

**Changed** — `Sources/Pre/SmartEntrySidebar.swift`: `SidebarSeparator` (`gap` or `line`, default `line`, `@AppStorage("PreSidebarSeparator")`). `gap` uses two sections and the system section spacing. `line` uses one list with a `SidebarDivider` row (an inset `Divider`, `.selectionDisabled()`, hidden from VoiceOver). `PreApp.swift`: Prototype › Group Separator picker. Launch argument: `-PreSidebarSeparator gap|line`.

**Verification** — `scripts/build-app.sh` and captures of both styles with `midTask` and `overflow`. The line sits centered between swift build and Lexer.swift and scrolls with the list. Arrow keys: clicking zsh, then ↓, selects swift build; ↓ again selects Lexer.swift, so the divider row is skipped.

**Tried and dropped** — `.environment(\.defaultMinListRowHeight, 1)` doesn't shrink the divider row (sidebar rows keep about a full row's height). A hairline drawn as an offset overlay on the first recent row is clipped by the row cell and is invisible.

**Recommendation** — Use `line`. In a scrolled or long list, the section gap alone reads as accidental spacing. The line makes clear where stable entries end and the reordering ones begin, which DESIGN.md relies on ("a mixed list must stay calm"). It costs one row's height. Awaiting the human's choice; DESIGN.md Open question 5 stays open until then.

**Needs human check** — Pick gap or line from Prototype › Group Separator.

**Next** — See Current state.

## Step 1a · Tighter separator

**Request** — The human chose the line, but the space above and below it is too large.

**Changed** — `Sources/Pre/SmartEntrySidebar.swift`: `line` no longer uses a divider row. The last persistent entry shows the list's own bottom row separator (`.listRowSeparator(.visible, edges: .bottom)`, all others hidden), with `.alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }` so the line starts at the icon. `SidebarDivider` was removed. Prototype › Group Separator still offers Gap and Line (default Line).

**Verification** — `scripts/build-app.sh` and captures. The line sits at the boundary between swift build and Lexer.swift, spans from icon to badge, and adds no height (equal space on both sides, about half a row's padding). Selecting zsh leaves the line visible. Selecting swift build (the row above it) hides the line, the system's rule for separators next to a selection.

**Tried and dropped** — Section header holding the line: same full-row height, off-center, and a plain `Divider` turned vertical. Line plus section gap: the gap falls only below the line, so it looks lopsided.

**Needs human check** — Whether the separator hiding while the last persistent row (or the first recent row) is selected is acceptable.

**Next** — See Current state.

## Step 1a · Separator gap in between

**Request** — The tight separator gap is too small. Make it between the tight version and the divider-row version, using the system list.

**Changed** — `Sources/Pre/SmartEntrySidebar.swift`: the `line` style keeps the list's bottom row separator on the last persistent entry, and adds `SidebarSeparator.padding` (6 pt) of bottom padding to that row and top padding to the first recent row.

**Verification** — `scripts/build-app.sh` and cropped captures. Text to line measures about 21 pt on each side (tight was about 15 pt, the divider row about 32 pt), and the line is centered. When swift build or Lexer.swift is selected, its highlight is 6 pt taller than other rows, with the text off-center toward the line side, and the line hides.

**Tried and dropped** — `.environment(\.sidebarRowSize, .small)` on the divider row alone: still a full row. A line overlaid from the last persistent row into the section gap (red probe at +14 pt): clipped, invisible.

**Finding** — With the system sidebar list, the spacing between two groups comes in fixed steps: none (row separator), the section gap (about 13 pt, where nothing can be drawn), or a full row. Any space in between has to come from padding inside the neighboring rows, and that padding is covered by their selection highlight.

**Needs human check** — Whether the taller, off-center highlight on those two rows is acceptable.

**Next** — See Current state.

## Step 1a · Separator option 2

**Request** — Use option 2: split the padding evenly above and below the text.

**Changed** — `SidebarSeparator.padding` is now 3 pt of vertical padding on both the last persistent row and the first recent row.

**Verification** — `scripts/build-app.sh`; with swift build selected, the text is centered in the highlight, which is 6 pt taller than an ordinary row. The line hides while an adjacent row is selected.

**Next** — Run the swipe spike (see Current state).

## Swipe spike · right swipe opens a popup (system sidebar list)

**Request** — Use option 2 for the separator, commit, then run the swipe test.

**Changed**
- Committed `6228563` (compact title bar, flat sidebar toggle, group separator) before starting.
- `Sources/EditorCore/SwipeTracker.swift` + `Tests/EditorCoreTests/SwipeTrackerTests.swift`: axis lock (6 pt of travel, horizontal must beat vertical by 1.5×), commit at 64 pt, resistance past 96 pt, outcomes openPopup, close or cancel.
- `Sources/Pre/SwipeController.swift`: a per-window local `NSEvent` scroll-wheel monitor (only this window's precise, phased events). `began` over a row is held back with any events while the axis is undecided. Horizontal: the gesture is claimed, the row offset follows, and the momentum events afterwards are swallowed. Vertical, or released without enough movement: the held events are replayed to the list's `NSScrollView` via `scrollWheel(with:)`. Hit-testing uses row frames reported in window coordinates, choosing the nearest row center within 16 pt. Popup present and dismiss, `Motion.spring` (`-PreAnimationScale N` slows it), `WindowReader`, `-PreSwipeDebug YES` (log to `/tmp/pre-swipe.log`), and `-PreSwipeDisabled YES` (control).
- `Sources/Pre/PopupLayer.swift`: a window-level overlay. The card starts at the row's frame with the row's look, grows to the popup frame over the main area (at most 760×560, centered), and crossfades the row label into the header while revealing content laid out at final size. Esc or ✕ shrinks it back into the row. Reduce Motion: a crossfade in place.
- `SmartEntrySidebar.swift`: `SidebarEntryRow` (offset, popup and close hints behind the row, frame reporting, context-menu Open as Popup). `SmartEntryRow(accentIcon:)` for the popup's copy of the row.
- `scripts/swipe.swift` (synthetic trackpad gesture: phased, continuous, pixel deltas; `--no-end` and `end`), `scripts/test.sh` (see below). `build-app.sh` now builds in `.build/app`.

**Verification**
- `scripts/test.sh`: 12 tests in 2 suites passed (7 new SwipeTracker tests).
- Bundled app with `-PreAnimationScale 8` and `scripts/swipe.swift` on Lexer.swift (100, 258):
  - A 50 pt partial swipe with fingers down: all 10 movement events reached the monitor, the row content sat 50 pt right, and the gray popup hint showed behind it.
  - Releasing there sprang the row back.
  - A 110 pt swipe: the captures show the card growing from the row with its label moving into the header, ending as a centered popup.
  - Esc: the card shrank back into the row and was removed; the row looked normal afterwards.

**Findings**
- Once the list's scroll view receives a `began`, the rest of the gesture bypasses local event monitors (responsive scrolling). Hence the hold-and-replay design. Before it, only `began` reached the monitor.
- Synthetic phased scroll events don't scroll the sidebar list even with the monitor disabled (`-PreSwipeDisabled YES`), so vertical pass-through can't be checked by script.
- `withAnimation(_:completion:)` didn't fire for the popup dismissal; removal is scheduled after `Motion.duration` instead.
- Bare `swift test` fails on about half of incremental runs ("plugin for module 'TestingMacros' not found"); use `scripts/test.sh`.

**Needs human check (real trackpad)**
1. Vertical two-finger scrolling over sidebar rows still feels normal (it starts after about 6 pt of travel), including momentum and the bounce at the ends.
2. A right swipe on a row follows the fingers in the right direction with natural scrolling both on and off, springs back when released early, and opens the popup when released past the hint turning blue.
3. A right swipe on the selected row: the highlight stays put while the content moves. Is that acceptable?
4. Right-click › Open as Popup grows the popup from the row.
5. Reduce Motion on: the popup crossfades in place.
6. The system "swipe between pages" gesture setting doesn't interfere.

**Next** — See Current state.

## Swipe spike · Force Touch-style transform

Human request: the slide-then-pop felt off; the entry itself should gradually transform into the view with the swipe, like Force Touch.

- `SwipeTracker` adds `transformFraction` (right travel / 200 pt, then resists to at most 1.04), `isPastCommit`, and a smoothed `velocityX`. Release opens at 64 pt or with a fast flick (≥10 pt/event); pulling back (≤ −2 pt/event) cancels even past 64 pt. Tests: `transformFollowsTravelThenResists`, `leftSwipeDoesNotTransform`, `pullingBackPastCommitCancels`, `quickFlickCommitsEarly` (16 pass).
- `SwipeController.Popup` replaces `isPresented: Bool` with `fraction` plus `isTracking`. A right swipe creates the card at the row frame and sets the fraction under the fingers. Release springs it to 1 or back to 0. A haptic `.levelChange` fires when crossing the commit point. A left swipe still slides the row to the close hint.
- `PopupLayer` derives everything from the fraction: frame interpolated from row to target, corner radius 6→14, surface and content fading in early, the row label handing off to the scaled header title, shadow, and a 12% window dim. Clicking the dim closes. Content is scaled with the card, not clipped.
- Verified with `scripts/swipe.swift 100 258 <d> 0 10 --no-end` on Lexer.swift: 50 pt gives a small card grown out of the row; 100 pt is half grown with the scaled header and content; 160 pt is nearly full, and the row's slot stays empty. Releasing after 100 pt settles into the centered popup. Esc shrinks it back and the row reappears. A 40 pt slow swipe released shrinks back with nothing left over.

**Needs human check:** whether the transform feels attached to the fingers on a real trackpad (200 pt of travel for the full size), whether the haptic tick at the commit point is felt, and whether the flick and pull-back thresholds feel natural.

**Next:** have the human try the Force Touch-style swipe on a real trackpad and tune `transformDistance`, `commitDistance` and the velocity thresholds in `SwipeTracker.Configuration`; then continue step 1 as before.

## Swipe spike · No jump at the start of the transform

Human request: commit first (done: `aa4a044`). The card's first frame didn't match the list row, so the swipe began with a sudden jump.

- Cause: the card's copy of the row was laid out by `Label`'s plain style, while the sidebar list styles row labels itself. The icon was smaller and about 6 pt to the left, and the label band was 12 pt tall (scaled header height) instead of the row's 21 pt, which put the copy about 8 pt high.
- `SmartEntryLabelStyle` in `Sources/Pre/SmartEntrySidebar.swift`: the list keeps its default style; the card's copy (`standalone`) uses measured metrics. `PopupCard` takes `rowHeight` and grows the label band from the row's height to the scaled header's.
- Verified with `-PreAnimationScale 10` and `scripts/swipe.swift 100 258 8 0 4 --no-end` followed by `end`, capturing near fraction 0 and measuring ink extents in pixels: icon x 44–71, y 492–527 (list: 493–527); text x 94–219, y 500–519, identical to the list. The chat row with a badge matched within 1 pt. Mid-swipe frames at 30 pt and 70 pt still read as one growing card. 16 tests pass.

**Note:** the card's icon is slightly less vivid than the list's (measured 0.26, 0.56, 0.97 against 0.02, 0.63, 1.00). The list draws icons with vibrancy; `.tint`, `controlAccentColor`, `systemBlue`, plus-lighter blending and a material backing all fail to reproduce it. A crossfade from the real row showed a double, because the card moves about 2 pt per point of finger travel.

**Needs human check:** on a real trackpad, whether the start of the swipe now feels seamless, and whether the slight icon color change is noticeable.

**Next:** as above, try the swipe on a real trackpad and tune `SwipeTracker.Configuration`; then continue step 1.

## Swipe spike · Quick swipes settle quickly

Human request: the animation after a quick swipe is a bit slow.

- Cause: every release played the same 0.42 s spring from rest, so a fast swipe slowed to a stop and restarted.
- `SwipeTracker.move(dx:dy:time:)` now tracks finger speed in points per second from event timestamps. `releaseSpeed(at:)` returns 0 if the fingers paused for 50 ms or more before lifting. `transformRate(speed:)` converts the speed to fractions per second. Test: `releaseSpeedFollowsTimestampsAndExpiresAfterAPause` (17 pass).
- `Motion.release(rate:from:to:)`: a 0.3 s `interpolatingSpring` that starts at the fingers' speed (SwiftUI's initial velocity is per remaining distance, capped at 30). Used when a swipe opens the card, and when a swipe that was moving back cancels. Buttons, Esc and the context menu keep `Motion.spring`.
- Verified in the bundled app with `scripts/swipe.swift`: a quick 80 pt swipe (5 steps) was already fully open at the first capture after release. A quick 40 pt flick (3 steps) opens; a slow 40 pt swipe (10 steps) springs back; Esc closes.

**Needs human check:** on a real trackpad, whether quick swipes now feel continuous, and whether 0.3 s suits slow releases.

## Swipe spike · Popup opens at the pointer

Human request: commit (done: `e3d7223`), then have the popup appear where the cursor is, to minimize movement.

- `Sources/EditorCore/PopupPlacement.swift`: the header is centered on the anchor's height and the title inset lines up with the row label, so the row turns into the header in place and the body unfolds down and to the right. The frame is clamped inside bounds with an 8 pt margin and shrinks to fit. Tests in `PopupPlacementTests` (21 pass).
- `SwipeController.Popup.anchor`: the pointer's x (`mouseLocationOutsideOfEventStream`) at the row's midY, recorded when a swipe or Open as Popup creates the popup. `targetFrame(for:)` replaces `popupTargetFrame`. The bounds are the window below the toolbar, sidebar included. A popup with no row still opens centered over the main area. `PopupMetrics` holds the header height and title inset.
- Verified in the bundled app with `scripts/swipe.swift`. On Lexer.swift (100, 258), a 100 pt held swipe shows a half-grown card with its header already on the row, and on release the popup's header sits where the row was, covering the sidebar. On Parser.swift (100, 374), near the bottom, the popup is pushed up to fit, so its header is about 30 pt above the row.

**Note:** the human confirmed that the popup may cover the sidebar, including the row it came from.

## Swipe spike · Popup clears the icon column, start frame exact again

Human request: the pointer placement put the first frame slightly off again; move the popup right so it doesn't cover the leftmost icons.

- `PopupMetrics.iconClearance` (26 pt): the popup's left edge sits just right of the sidebar's icon column, and its header title lands there.
- The row label copy is now drawn by `PopupLayer` above the card, at the row's size. It travels on its own eased path (`ramp(0…0.3)`) from the row to the scaled header title, so it doesn't move in the first frames and isn't clipped by the card. Before, it rode on the card's left edge, which moved left toward the clamped popup frame.
- The earlier calibration of `SmartEntryLabelStyle` came from a spring-back frame that overshoots, which left the copy 1 pt left at rest. It is now calibrated at 8 pt of held travel: `offset` is (1, 0).
- Verified by measuring ink extents at 8 pt of held travel on Lexer.swift. Text is at x 94–219, y 500–519, identical to the list; the icon's top edge differs by 1 px of anti-aliasing. The chat row is within 0.5 pt. At 16 pt and 30 pt the label moves smoothly right (1 pt, then 5 pt). After release, the popup sits right of the icon column and the other rows' icons stay visible. 21 tests pass.

## Swipe spike · Popup opens just right of the pointer

Human request: place the popup slightly right of the mouse, like a context menu.

- `PopupPlacement.frame(size:pointer:bounds:headerHeight:pointerGap:margin:)`: the leading edge is at pointer.x + 4 and the header is centered on the row's height, clamped inside the window (shifting left near the trailing edge). `PopupMetrics.iconClearance` is removed. Tests updated (21 pass).
- Verified in the bundled app with the pointer at (100, 258) on Lexer.swift. The settled popup's left edge measured 104 pt with the header on the row. A 100 pt held swipe shows the half-grown card right of the pointer. The first frame at 8 pt of travel is pixel-identical to the row.

**Note:** twice, a held swipe captured right after `osascript … activate` and an Esc showed no card, though releasing opened the popup. The same sequence without that activation step (an 8 pt swipe released, then a 100 pt hold) works, and the `began` log shows no stale popup. Treat it as a test-harness artifact unless it shows up on a real trackpad.

## Swipe spike · Left swipe outside the popup closes it

Human request: a left swipe in the blank area of an open popup should close it with the fingers, like opening.

- `SwipeTracker.closingFraction` (1 at rest, 0 after `transformDistance` of left travel; right travel keeps it open), `closingRate(speed:)`, and `isPastCloseCommit`. Tests `closingRunsTheTransformBackwards` and `closingRateFollowsLeftwardSpeed` (23 pass).
- `SwipeController`: a `began` outside the open popup's frame starts a closing swipe (`isClosing`), with the same hold-and-replay. Horizontal travel drives `fraction` down through the same transform, so the card shrinks back into its row (whose frame is refreshed first). There is a haptic tick at the close commit point. On release, closing past 64 pt or with a left flick finishes with the fingers' speed (`dismissPopup(rate:)`); otherwise it springs back open (`reopenPopup`). If no scroll view sits under the gesture, a vertical gesture is replayed through `window.sendEvent`. Swipes that start over the popup are left to its content.
- Verified in the bundled app: open Lexer.swift with `scripts/swipe.swift 100 258 120 0 8`, then `scripts/swipe.swift 950 400 -100 0 10 --no-end` shows a half-shrunk card. Releasing closes it and the row reappears. A slow −30 pt swipe springs back open. A vertical swipe in the blank area leaves the popup open.

Human checked on a real trackpad: no issues.

## Swipe spike · Entry stays hidden while its popup is open

Human request: keep the entry hidden from the sidebar while its popup is open, so the animation reads more naturally.

- `SidebarEntryRow.rowOpacity` is 0 whenever the popup is for this entry, open or not. The empty slot keeps its place in the list, and closing shrinks the card back into it.
- Verified in the bundled app: after `scripts/swipe.swift 100 258 120 0 8`, Lexer.swift's slot is empty while the popup is open. After `scripts/swipe.swift 950 400 -120 0 8` closes it, the row's ink extents match the list at rest (icon x 44–71, text x 94–219).

## Design · One place at a time

Human request: decide whether a selected (already open) entry should open as a popup. Decision: no, it shows where it already is. Record it in the design only.

- `DESIGN.md` §2 Smart entry interactions, new bullet **One place at a time**: an entry is a view or a popup, never both. Its row is hidden while it is a popup. A right swipe on an entry already open as a view starts the transform, resists and springs back, and its view flashes.

**Note:** not implemented. The check is "open as a view" (an entry may be open in a split that isn't focused), not "selected", so it belongs to PLAN step 2's layout model. Until then a right swipe on the selected row still opens a popup.

## Step 1a · Separator spacing 3 pt → 5 pt

Human request: slightly more space above and below the separator, or confirm the current spacing is closer to Apple's design.

- `SidebarSeparator.padding` goes from 3 to 5 pt (on both rows next to the line). Reasoning: an `NSMenu` separator leaves about 5–6 pt each side, and Apple's sidebars separate groups with sections (about 13 pt, judged too large earlier), so 3 pt was tighter than either. 5 pt matches the menu rhythm.
- Verified with a side-by-side capture of the midTask fixture at 3 pt and 5 pt: the line stays evenly spaced between swift build and Lexer.swift, with 2 pt more on each side.

**Needs human check:** whether 5 pt looks right; 4 pt is the in-between if it reads as too loose.

## Step 1a · Separator with margin, uniform row heights

Human request: every row must be the same height (padding 0 pt), but keep a separator with margin if possible.

- The padding approach is gone: it made the two rows next to the line taller, and so their selection highlights.
- New default `SidebarSeparator.gapLine` ("Gap with Line" in the Prototype menu): two native `Section`s give about 13 pt between the groups with uniform rows, and `SeparatorLineOverlay` draws a hairline (`.separator`, 16 pt side insets) in the middle of the gap. The overlay sits on the `List`, because the list clips drawing inside rows. The last persistent row and the first recent row report their global maxY and minY into `SeparatorLineGeometry.Line`, a nested `ObservableObject` so scrolling redraws only the line. When a row scrolls out (`onDisappear`), the line follows the other at the last known gap. It hides when both are gone, or when it is under the toolbar or input box. `.line` (the native separator, no padding) and `.gap` remain for comparison.
- `scripts/pointer.swift` now clears modifier flags. A synthetic click had inherited Control, opened the context menu, and that menu's Open as Popup was hit on the Workspaces row.
- Verified in the bundled app. midTask: the line sits centered in the gap, and selecting Lexer.swift gives a normal-height highlight with the line still visible. overflow: after one −60 px scroll and then another, the line follows the gap. Scrolled 10 lines, the gap is under the toolbar and the line is hidden. Scrolled to the end, there is no stray line (before the fix it stayed over GeneratedFile23). Back at the top, it returns. 23 tests pass.

Human checked: works.

## Step 1b · Folders, explorer, Go menu, AFM3

Human request: proceed to the next step (finish step 1).

- **One folder per window**: `PreApp` uses `WindowGroup(id: "workspace", for: URL.self)`. The window's title is the folder name, with a proxy icon (`navigationDocument`). A window with no folder shows No Folder Open, with Open Folder… and up to five recent folders.
- **File › Open Folder… (⌘O) and Open Recent** (`WorkspaceCommands.swift`, `WorkspaceRegistry.swift`): if the key window has no folder, the folder opens there; if a window already holds it, that window comes forward; otherwise a new window opens. A folder that no longer exists is dropped with a beep. `EditorCore/RecentFolders.swift` holds the list logic.
- **Projects → file explorer** (`FileExplorer.swift`, `EditorCore/FileTree.swift`): opening a folder selects `Projects`. The explorer lists folders first in Finder order, hides `.git` and `.DS_Store`, and treats packages as files. Folders are read only when first expanded. Click the chevron, double-click or press Return to toggle; Right and Left arrows expand, enter, collapse and climb. Expansion and selection persist per window across entry switches. Files don't open yet (step 2).
- **Go menu** (`GoCommands`): the key window's persistent entries, ⌘1…⌘9 (Xcode navigator style; Finder's Go menu mirrors its sidebar). It's a proposal for DESIGN open question 8. Prototype › Sidebar Contents has a new default, Workspace (the real entries: Projects, Workspaces).
- Tests: `RecentFoldersTests`, `FileTreeTests`, `FileOutlineTests` (35 tests pass).

Verification (bundled app, `/tmp/prefolders/{Alpha,Beta}`, driven by System Events and `scripts/pointer.swift`):
- ⌘O → ⇧⌘G → path in the empty window: the window became Alpha and listed Sources, .gitignore, Package.swift and README.md, without `.git`. ⌘O → Beta from Alpha opened a second window (`Beta, Alpha`). Open Recent listed Beta, Alpha, then Clear Menu. Choosing Alpha from Beta brought Alpha forward with no third window.
- Go menu items Projects and Workspaces were enabled. Go › Workspaces selected Workspaces in Alpha only, and ⌘1 returned to the explorer with its expansion kept.
- Explorer: Right ×3 expanded Sources, entered Parser and expanded it (Lexer.swift, Tokens.swift indented). Left ×3 climbed and collapsed. Three chevron clicks toggled cleanly. The first version, with nested `DisclosureGroup`s, drew a stale Parser row over README.md; this is fixed by the flat outline.
- Launched with `-NSQuitAlwaysKeepsWindows YES`, quit and relaunch restored both the Alpha and Beta windows with their folders.
- `codesign -dvv build/Pre.app` showed `Authority=Pre Local Signing`. `scripts/test.sh` and `swift build` pass.

**Fixed along the way:** every new window after the first opened with a 144 pt sidebar (below the 200 pt minimum, which truncated Workspaces). With `.frame(minWidth: 200, idealWidth: 240)` it now opens at 200 pt, not the 240 pt ideal.

**Needs human check:**
- Keyboard focus in each window: Tab between the sidebar, the explorer and the input box, and arrow keys after clicking into each list.
- The title-bar proxy icon (hover the title, then Command-click for the path menu).
- Whether ⌘1…⌘9 and the Go menu name are right for persistent entries.
- Whether a 200 pt sidebar for new windows is acceptable.

**Note:** with the default setting (close windows when quitting), relaunching gives one empty window. Open Recent doesn't feed the Dock's recent items (`NSDocumentController` isn't used). `Changes` and the other persistent entries join the real sidebar with their own steps. The explorer doesn't refresh from disk until step 3.

## Step 1c · Main and reference folders, Home

Human request: rename the no-folder page to Home; once a folder is open, unpin Home and give each folder its own entry; several folders per window, but keep Git simple. Decided: one main folder per window plus any number of reference folders. Reference folders are editable, Open Folder and Add Reference Folder are separate commands, and Make Main Folder is deferred.

- `DESIGN.md` §3: Folders replace Projects, with new rules for main and reference folders and for Home. `PLAN.md`: Workspace ownership and the menu checklist are updated to match.
- `EditorCore`: `SmartEntry.Kind` replaces `projects` with `home`, `mainFolder` and `referenceFolder`. Entries carry an optional `url`, and folder entry IDs are `folder:<path>`, so a folder keeps its ID if it changes role later. `WindowFolders` handles the main folder, the references and the entry list, including Home. `ReferenceStore` reads and writes `.pre/references.json` (absolute paths; it skips missing folders and writes nothing until a folder has had a reference). The fixtures now show a main folder (`pre`) and a reference (`swift-syntax`).
- App: `WorkspaceWindowModel` holds `WindowFolders` and one explorer per folder. File › Add Reference Folder… (⌥⌘O, multi-select, disabled without a main folder). Go › Home (⇧⌘H) at the top of the Go menu. `HomeView` replaces NoFolderView; once a folder is open it adds an Add Reference Folder… button. A reference row's context menu has Remove Reference. References use the `books.vertical` icon.
- `scripts/pointer.swift rightclick x y` was added.
- Tests: `WindowFoldersTests` (40 tests pass).

Verification (bundled app, `/tmp/prefolders`):
- At launch with no folder, the sidebar shows Home and Workspaces, and the page offers Open Folder… and the recent folders. Clicking Alpha there made it the main folder, and its sidebar row replaced Home.
- ⌥⌘O → Beta: the sidebar showed Alpha, Beta (reference icon) and Workspaces, with Beta's files in the main area. `.pre/references.json` listed `/tmp/prefolders/Beta`. The Go menu showed Home, Alpha, Beta and Workspaces. Add Reference Folder… was enabled.
- ⇧⌘H: Home appeared below the separator as an unpinned, selected entry, with both buttons. Clicking Beta there opened a new window with Beta as its main folder (`Beta, Alpha`).
- Remove Reference from Beta's context menu removed the row and its Go menu item, and the JSON list was emptied.
- With `-NSQuitAlwaysKeepsWindows YES`, quitting and relaunching restored Alpha with Beta as a reference.
- `-PreSidebarFixture midTask` shows the pre and swift-syntax rows above Changes.

**Needs human check:**
- Whether the reference icon (`books.vertical`) and the order (main, references, then other persistent entries) read well.
- Whether Home as an unpinned entry below the separator feels right.
- Whether Open Recent should offer "add as reference" too; today it always opens as a main folder.

**Note:** a folder can be one window's main folder and another window's reference; nothing prevents it. Agents getting references as extra folders (`--add-dir`) comes with the agent steps. A left swipe to remove a reference waits for closing in step 2. `.pre/` is created inside the user's main folder on first add; decide in step 2 whether `.pre/` should be gitignored by default.

## Fix · Right swipe stopped opening popups after a folder opened

Human request: find out why the right-swipe popup no longer works.

- Cause: with `-PreSwipeDebug YES`, every event logged `mine=-1`, meaning `SwipeController.window` was nil. The event monitor was still installed but ignored every event. Opening a folder changes the window's title and proxy icon, and SwiftUI rebuilds part of the tree. The old `WindowReader` view left the window *after* the new one had joined it, so its `nil` report overwrote the window. This regressed in step 1b. It never showed with fixtures, because there the folder never changes.
- Fix (`SwipeController.swift`): `WindowReader` reports only non-nil windows. The controller holds the window weakly, so it still clears when the window closes. The debug log now prints the event's and the controller's window numbers.
- Verified in the bundled app: with Alpha opened from Open Recent in a launch window, `scripts/swipe.swift 100 88 120 0 8` opened the Beta popup, and `scripts/swipe.swift 950 400 -120 0 8` closed it with the row back in place. In a second window (Beta opened from Open Recent), a swipe on its folder row opened the popup. The midTask fixture still opens swift build as a popup. 40 tests pass.

**Note:** a right swipe on the selected row still opens a popup and leaves an empty highlighted slot; DESIGN's "one place at a time" lands with step 2. The explorer lists the main folder's own `.pre/`; decide in step 2 whether to hide it.

## Step 1d · `.pre/` hidden and kept out of Git

Human request: hide `.pre`, and by default keep it out of commits even when it isn't in `.gitignore`, unless turned off in settings. Decided: `.pre/` writes its own `.gitignore` of `*`, so every Git client honors it, agents included. Everything in `.pre/` stays local for now (option a); shared task files are a later decision.

- `EditorCore/PreFolder.swift`: `prepare(main:keepOutOfGit:)` creates `.pre/` and applies the setting. `applyGitSetting` writes `.pre/.gitignore`, or removes it only if it still has Pre's exact content (a hand-edited one is kept). `ReferenceStore.save` goes through `prepare`. `FileTree.excludedNames` now includes `.pre`.
- App: `WorkspaceWindowModel.keepsDotPreOutOfGit` reads `PreKeepDotPreOutOfGit` (default on; use `bool(forKey:)`, since a launch argument is the string "NO"). Opening a main folder applies the setting to an existing `.pre/`. The main folder's context menu has **Reveal .pre in Finder** (disabled until `.pre/` exists).
- `DESIGN.md` §3: new rule that `.pre/` is personal. `PLAN.md` step 15: tasks are personal by default, plus an Edit Tasks command.
- Tests: `PreFolderTests`, including one that runs `/usr/bin/git` and checks that `.pre/` doesn't appear in `git status` (45 tests pass).

Verification (bundled app, `/tmp/prefolders/Alpha` made a Git repo):
- Opening Alpha, whose `.pre/` predated this step, wrote `.pre/.gitignore`. The explorer no longer lists `.pre`, and `git status --porcelain --untracked-files=all` doesn't mention it.
- Right-click Alpha → Reveal .pre in Finder: Finder opened with `.pre` selected.
- Relaunched with `-PreKeepDotPreOutOfGit NO`: the `.gitignore` was removed, and `git status` showed `?? .pre/`. Relaunched without the argument: the file came back, and `.pre` left `git status`.

**Note:** existing commits that already contain `.pre/` aren't affected; `.gitignore` only covers untracked files.

## Step 2a · Files open as smart entries

Human request: proceed to step 2 (implementation delegated to a Sonnet subagent, reviewed and rechecked by the lead agent).

- `EditorCore/MainAreaLayout.swift`: `MainAreaLayout` (Codable split tree: `Node.leaf(viewID, entry:)` / `.split(Axis, first:, second:)`, focused view), `Location` (`.replace(view)` / `.split(view, Edge)`), `open(_:at:)` (an entry already in a view is only focused: one place at a time), `close(_:)` / `close(entry:)` collapsing the parent split, `leadingView`, `focusedEntry`. `DefaultLocation`: files replace the leading view ("next to the sidebar"); every other kind replaces the focused view; an empty layout gets one view. `RecentFiles` (newest first, deduplicated, limit 20).
- `SmartEntry.file(_:relativeTo:)`: id `file:<canonical path>`, detail is the folder-relative directory, non-persistent.
- App: `FileBuffer.swift` holds one buffer per file in `WorkspaceWindowModel`. It reads UTF-8 (step 3 handles encodings) and owns its TextKit 1 storage, layout manager and scroll view, so text, selection, scroll and undo survive switching entries. Monospaced font, no wrapping, rich text, spelling, grammar, substitutions and link detection off, find bar on. The explorer's Return or double-click on a file calls `openFile(_:relativeTo:)`. The sidebar shows folder entries plus recent files. `MainArea` renders the layout's focused entry, full size only (no split rendering yet). New Edit › Find menu (`FindCommands`: ⌘F, ⌘G, ⇧⌘G, ⌘E via `performTextFinderAction`), because SwiftUI's default Edit menu has no Find items.
- Tests: `MainAreaLayoutTests` (55 tests pass).

**TextKit choice:** TextKit 1, for predictable performance and attribute handling with large files and the highlighting in step 4. Revisit at the 50k-line check.

Verification (bundled app, `/tmp/prefolders/Alpha`, System Events and `scripts/pointer.swift`; rerun `scripts/test.sh` and `swift build` by the lead agent: 55 pass):
- Opened Alpha, selected Sources, then Right, Down, Right, Down, Return: Lexer.swift's text showed in the main area, and a selected Lexer.swift row appeared below the separator (`build/screenshots/step2a-lexer.png`).
- Typed "ZZ", clicked Alpha: the explorer returned with Sources › Parser still expanded (`step2a-back-explorer.png`). Clicked Lexer.swift: the text came back with "ZZ" (`step2a-back-file.png`).
- ⌘F with the caret in the text showed the find bar (`step2a-find.png`).
- The first build drew black text on the dark background; fixed with `NSColor.textColor`.

**Not verified:** a real mouse double-click (Return used), stepping through find matches, opening a file from a reference folder (same code path), a right-swipe popup on a file entry (it shows the placeholder, not the text), and a non-UTF-8 file's error view.

**Needs human check:**
- Whether a file replacing the explorer (default location: the leading view) feels right, or whether a file opened from the explorer should split beside it.
- Double-click on a file in the explorer with a real mouse.

**Note:** `/tmp/prefolders/Alpha/Sources/Parser/Lexer.swift` was empty, so the subagent wrote a six-line snippet into it (Tokens.swift is still empty). A file row stays in the sidebar after its view is replaced; `RecentFiles.remove` waits for swipe-left close (step 2 later slice). There's no sync yet from layout focus back to sidebar selection; it'll be needed once splits render. Save, the edited dot and close prompts are still to come in step 2.

## Step 2b · Splits, drag to split, location memory

Human request: commit step 2a and proceed (implementation delegated to a Sonnet subagent, reviewed and rechecked by the lead agent).

- `EditorCore/MainAreaState.swift`: `DropZone` (an edge band of 25% of the width or height, the nearest edge wins proportionally, corner ties go to left/right, the middle replaces), `LocationMemory` and `MainAreaState` (layout plus memory: `open(entry)` for clicks, `open(entry, at:)` for drops and menus, `close`, `prune`), and `MainAreaStore` for `.pre/main-area.json`.
- **Location rule:** each entry remembers its last view slot (view ID) and a fallback (the entry and edge it split from, or the entry it replaced). On click: replace the remembered slot if it still exists; else split or replace the fallback anchor if it's open; else `DefaultLocation`. An entry already in a view is only focused by a click. A drop or menu split moves it, and dropping it on its own view only focuses it.
- **`.pre/main-area.json`:** `{version: 1, state: {layout: {root, focusedView, nextViewID}, memory: {records: {entryID: {view, fallback}}}}, recentFiles: [absolute paths]}`. On load, entries whose file or folder is gone are pruned and their splits collapse. Nothing is written without a main folder.
- App: `MainAreaTree.swift` renders the tree with `HSplitView`/`VSplitView`. Dividers drag, but proportions aren't saved and each split starts equal. Each view has a header (only with two or more views) that is bold and has an accent line when focused. A click anywhere focuses the view, through a local `leftMouseDown` monitor, since AppKit content swallows SwiftUI taps. Sidebar selection and focus follow each other.
  - Sidebar rows drag with the custom type `com.pre.smart-entry`, declared in `Info.plist`, onto a `DropDelegate` with a drop-zone highlight.
  - The row context menu has Open, Open to the Right, Open to the Left, Open Above and Open Below.
  - View › Close View has no shortcut. The lead agent removed the View menu split items: the selected entry is always the focused one, so they did nothing.
  - `TextEditorView` now claims the shared scroll view only once it joins a window: split views built extra containers that stole it and left the view blank. Opening a main folder replaces the brief Home layout with the saved one.
- `scripts/pointer.swift drag x1 y1 x2 y2 [--no-up]`.
- Tests: `MainAreaStateTests` (69 tests pass).

Verification (bundled app, `/tmp/prefolders/Alpha`, Tokens.swift given a few lines; screenshots in `build/screenshots/step2b-*.png`; `swift build` and `scripts/test.sh` rerun by the lead agent after the View menu change):
- A synthetic drag of the Tokens.swift row onto the right edge of Lexer.swift made a Lexer.swift | Tokens.swift split with Tokens.swift focused, and wrote it to `.pre/main-area.json` (`step2b-11`).
- Focus: an accent line and bold header on the focused view, and the sidebar selection followed (`step2b-13`, `-14`).
- `pkill`, then relaunch with `-NSQuitAlwaysKeepsWindows YES`: the same split and the file rows came back (`step2b-13`).
- View › Close View collapsed the split and kept the entry in the sidebar (`step2b-17`). Clicking Tokens.swift then split it back to the right of Lexer.swift, the fallback (`step2b-18`). The context menu's Open Below on Tokens.swift stacked Lexer.swift over Tokens.swift (`step2b-19`).
- Clicking the Alpha row went to Alpha's remembered slot. Reopening an entry in a slot that still exists is covered by `reopenReturnsToRememberedSlotAfterBeingReplaced`, not reproduced click by click.
- After the change, the View menu reads Show Tab Bar, Show All Tabs, Show Sidebar, Close View, Enter Full Screen.

**Not verified:** the drop-zone highlight while hovering (no frame captured mid-drag), pruning in the app (unit-tested only), and swipes: `scripts/swipe.swift` events no longer reach the app, though `scripts/scroll-sidebar.swift` events do (checked with `-PreSwipeDebug YES`: `/tmp/pre-swipe.log` gets the plain scroll events but none of the phased gesture). The subagent saw the same with the build before 2b, so it isn't a regression of this step, but right-swipe popups and left-swipe close are unchecked since step 1d.

**Needs human check:**
- Right swipe on a sidebar row opens a popup, and a left swipe in the popup closes it (real trackpad).
- Dragging a sidebar row with a real mouse: the highlight follows the zone under the pointer, and the drop splits or replaces.
- Whether the view header (shown only with two or more views) and the focus accent read well.

**Note:**
- Restoring a window that holds a fixture (`-PreSidebarFixture`) still shows the restored folder's saved layout in the main area.
- Several restored windows can stack at the same position, and window-relative scripts pick the first one CGWindowList lists.
- Split proportions should be saved with Workspaces (step 2f).

## Step 2b follow-up · Sidebar gestures and editor cursor

**Request** — Fix intermittent drags, swipes after dragging, and the I-beam persisting outside the editor.

**Changes** — SmartEntrySidebar uses a native row drag source. A click opens on release and crossing the drag threshold starts one AppKit session. MainAreaTree accepts drops in an empty layout and limits hover updates to zone changes. WorkspaceWindow resolves swipes and drops against the current entries, including newly opened files and prototype rows. SwipeController clears unfinished gesture tracking at drag start. FileBuffer restricts the editor cursor rectangle to visible text view bounds and restores the arrow on exit.

**Verification** — `swift build`, `scripts/test.sh` (69 tests), `scripts/build-app.sh`. In the signed bundle launched with `open -n build/Pre.app --args -PreSidebarFixture midTask -PreSwipeDebug YES`, ran `scripts/pointer.swift` with Swift and drag arguments `50 181 1000 680`, `185 120 625 220`, then `90 213 780 680`. Screenshots showed Fix parser splitting beside Tokens.swift, then Changes and zsh in their drop locations. Clicking Workspaces opened it. After five View › Close View commands, dragging Fix parser into the empty area opened it. Moving from (500,505) in Lexer.swift to (100,505) in the sidebar changed the system cursor hotspot from (12,11) to (5,5), the arrow.

**Needs human check** — On a physical trackpad, swipe right on a recently opened file immediately after a completed or cancelled drag. Confirm the popup opens and vertical scrolling still works.

**Note** — In the scripted reproduction the native list sometimes swept its selection across unrelated rows instead of starting a drag. The phased events from `swift scripts/swipe.swift 80 180 140 0` still did not appear in the swipe debug log.

**Next** — Check the physical trackpad sequence above, then resume step 2c from Current state.

## Step 2b revision · Popup-style split views

**Request** — Rewrite the splitting system, give each view the popup appearance and animate layout changes while preserving splits.

**Changes** — MainAreaTree places cards by stable view ID using EditorCore/SplitGeometry. Splits support nested horizontal and vertical divisions, direct resizing, edge drops, center replacement and independent close buttons. PopupLayer and pane views use EntryCard for the same header, rounded surface, border and shadow. Tree changes animate with a spring. Reduce Motion disables layout travel. MainAreaLayout now focuses the nearest surviving sibling after a nested close.

**Verification** — `swift build`, `scripts/test.sh` (72 tests passed), `scripts/build-app.sh`. Launched with `open -n build/Pre.app --args -PreSidebarFixture midTask`; the saved Alpha layout restored with three cards. Used `swift scripts/pointer.swift` with `drag 670 220 735 220`, `drag 70 180 1045 220`, and `drag 70 120 850 680`. The divider moved, Fix parser split to the right of Lexer.swift, and Changes replaced Tokens.swift. Clicking the Fix parser close button expanded Lexer.swift. On the final build, repeated the edge split and `click 1060 73`; the focus border returned to Lexer.swift.

**Needs human check** — Animation pacing on the user's display and real-trackpad swiping after drag from the preceding step.

**Note** — Existing saved split trees and location memory load without migration. Divider sizes apply during the session; saving proportions remains with Workspaces.

**Next** — Resume step 2c from Current state, starting with FileBuffer and WorkspaceWindowModel; verify that typing marks a file dirty and Command-S saves it.

## Step 2b polish · Faster pane motion and stronger card contrast

**Request** — Commit prior work first, then speed up resizing and improve contrast.

**Changes** — Committed the two verified steps as f1296a0 and b0e57ac. MainAreaTree uses a 200 ms zero-bounce spring for split layout changes. PopupLayer shares the slate header, native editing surface and stronger card outline across panes and popups. The workspace canvas is graphite in dark mode and pale slate in light mode.

**Verification** — `swift build`, `scripts/test.sh` (72 passed), `scripts/build-app.sh`. Launched `open -n build/Pre.app --args -PreSidebarFixture midTask -AppleInterfaceStyle Dark` and repeated with `-AppleInterfaceStyle Light -NSRequiresAquaSystemAppearance YES`. Inspected window captures of Tokens.swift and Package.swift in both appearances. Dragging Fix parser with the compiled scripts/pointer.swift helper (`drag 70 180 1045 220`) produced a third pane on the right with the focus outline.

**Needs human check** — Whether the faster timing feels right during repeated splits on the user's display.

**Note** — The new polish remains uncommitted. Direct divider dragging follows the pointer, and Reduce Motion suppresses animated reflow.

**Next** — Resume step 2c from Current state. Start with FileBuffer and WorkspaceWindowModel and verify that editing marks a file dirty and Command-S saves it.

## Step 2b polish revision · Restore original colors

**Request** — Revert the palette while keeping faster resizing.

**Changes** — Restored the workspace background and shared popup/card surface, header and outline from b0e57ac.

**Verification** — `git diff b0e57ac -- Sources` shows only the 200 ms spring in MainAreaTree.swift. `scripts/build-app.sh` built and signed the app.

**Needs human check** — None specific to the revert.

**Note** — The animation change is still uncommitted.

**Next** — Resume step 2c from Current state. Start with FileBuffer and WorkspaceWindowModel and verify that editing marks a file dirty and Command-S saves it.

## Step 2b appearance · Adaptive card surfaces

**Request** — Soften the near-black appearance and make the workspace feel native to macOS.

**Changes** — MainAreaTree uses the native under-page color. PopupLayer uses a shared adaptive card fill and a lighter shadow for tiled panes. FileBuffer applies the same color to AppKit text and scroll views. FileExplorer lets the card surface show through its list.

**Verification** — `swift build`, `scripts/test.sh` (72 passed), `scripts/build-app.sh`. Opened the signed bundle with `open -n build/Pre.app --args -AppleInterfaceStyle Dark -PreSidebarFixture workspace`, pressed Command-N, and inspected Home. Repeated with `-AppleInterfaceStyle Light -NSRequiresAquaSystemAppearance YES`. Captures are in build/screenshots/home-native-{dark,light}.png.

**Needs human check** — Preference for the lighter dark-mode card on the user's display.

**Note** — Native neutral colors distinguish the surfaces. Dark cards use the under-page color lifted slightly toward white.

**Next** — Resume step 2c from Current state and verify that editing marks a file dirty and Command-S saves it.

## Step 2b appearance · Unified title bar

**Request** — Match the folder title bar to Home and slightly darken the card surface.

**Changes** — WorkspaceWindow hides the window toolbar background and title-bar separator. PopupLayer reduces the dark card fill's white blend from 7.5% to 4.5%.

**Verification** — `scripts/build-app.sh` built and signed Pre. Launched with `open -n build/Pre.app --args -AppleInterfaceStyle Dark -PreSidebarFixture workspace`. Captured the restored Alpha window, pressed Command-N, and captured Home with `scripts/capture-window.sh`. Both screenshots had the same center-column pixel values spanning the title bar and workspace gutter.

**Needs human check** — Preference for the darker card on the user's display.

**Note** — The title and folder proxy still use native window navigation.

**Next** — Resume step 2c from Current state. Start with FileBuffer and WorkspaceWindowModel and verify that editing marks a file dirty and Command-S saves it.

## Step 2b follow-up · Drag open panes by their titles

**Request** — Move an open view directly from its title bar.

**Changed** — Pane headers in Sources/Pre/PopupLayer.swift share EntryDragPointer with sidebar rows in Sources/Pre/SmartEntrySidebar.swift. The close button has its own hit area.

**Verification** — Ran `swift build`, `scripts/test.sh` (72 passed), and `scripts/build-app.sh`. In the signed bundle launched with `open -n build/Pre.app --args -PreSidebarFixture midTask`, ran `swift scripts/pointer.swift drag 420 73 850 130`. Package.swift moved from the left of Lexer.swift to a focused pane above it.

**Needs human check** — Physical trackpad feel.

**Note** — This interaction applies to main-area panes. Popup interactions remain scheduled for step 2d.

**Next** — Start Step 2c from FileBuffer.swift and WorkspaceWindowModel, following the save and close acceptance checks in Current state.

## Step 2b follow-up · Selected sidebar row popup animation

**Request** — Remove the blank blue selection bar during right swipe and match the bold title at the animation endpoints.

**Changed** — WorkspaceWindow projects the focused selection into the sidebar List, suppressing its highlight while the selected row is represented by a popup. SmartEntryRow applies the same selected title weight in the List and the overlay.

**Verification** — `swift build`, `scripts/test.sh` (72 passed), and `scripts/build-app.sh` succeeded. Launched with `open -n build/Pre.app --args -PreSidebarFixture minimal`, selected Home with `swift scripts/pointer.swift click 62 58`, opened with `swift scripts/swipe.swift 62 58 140 0`, and dismissed with Escape. Window captures showed an empty unhighlighted slot while open and the selected Home row on return. Held the opening frame with `swift scripts/swipe.swift 62 58 10 0 2 --no-end` and observed the bold Home title.

**Needs human check** — Judge the transition in motion on a physical trackpad.

**Note** — The model keeps the focused pane selected throughout the gesture.

**Next** — Continue step 2c from FileBuffer.swift and WorkspaceWindowModel using the save and close acceptance check in Current state.

## Step 2b follow-up · Fade the sidebar selection during a popup swipe

**Request** — Give the selected row’s highlight a simple transition.

**Changed** — SmartEntrySidebar draws an accent-colored selection behind the departing row and fades it over the first 30% of popup travel. With Reduce Motion, the source label fades in place too.

**Verification** — `scripts/test.sh` passed 72 tests and `scripts/build-app.sh` signed the bundle. With the minimal fixture, selected Home using `swift scripts/pointer.swift click 62 58`. Held the swipe with `swift scripts/swipe.swift 62 58 32 0 8 --no-end` and captured the dimmer selection. Releasing with `swift scripts/swipe.swift 62 58 end` restored the highlight. A 140-point swipe removed the highlight and Escape restored it. Checked held-frame captures against the native selection to align the transition.

**Needs human check** — Judge the fade timing on a physical trackpad and with Reduce Motion enabled.

**Note** — The transition uses the existing popup fraction in both directions.

**Next** — Continue step 2c from FileBuffer.swift and WorkspaceWindowModel using the save and close acceptance check in Current state.

## Step 2b follow-up · Highlighted entry icon

**Request** — Keep the highlighted entry’s icon white during the popup animation.

**Changed** — In SmartEntrySidebar.swift the animated row uses a white symbol when selected and the accent color otherwise.

**Verification** — Rebuilt with `scripts/build-app.sh`. In the minimal fixture, selected Home and held an opening frame with `swift scripts/swipe.swift 62 58 8 0 4 --no-end`. Captured a white Home icon. Ended the gesture and repeated at (62, 90) on unselected Workspaces, which showed a blue icon.

**Needs human check** — Physical trackpad feel remains pending.

**Note** — Opening and dismissal use the same animated row.

**Next** — Continue step 2c from FileBuffer.swift and WorkspaceWindowModel using the save and close acceptance check in Current state.

## Step 2b follow-up · Match the swipe to sidebar focus

**Request** — Match the swipe colors to the grey sidebar selection after focusing a pane.

**Changed** — SwipeController samples whether the source list owns keyboard focus as the popup starts. PopupLayer and SmartEntrySidebar use that state for the animated selection fill, title and symbol.

**Verification** — `scripts/build-app.sh` produced the signed app and `scripts/test.sh` passed 72 tests. With the minimal fixture, `swift scripts/pointer.swift click 62 90` followed by `swift scripts/pointer.swift click 850 620` and a window capture showed the native grey Workspaces row and accent icon. The synthetic scroll events did not reliably reach the intended window during the color check.

**Needs human check** — Compare the initial swipe frame after focusing a pane and after focusing the sidebar.

**Note** — Capture focus before masking the List selection for the popup.

**Next** — Try a right swipe on a selected entry with focus first in its pane and then in the sidebar. Confirm the highlight starts grey or blue respectively, then continue step 2c.

## Step 2b follow-up · Selected title spacing

**Request** — Match the highlighted sidebar entry’s letter spacing during the swipe.

**Changed** — SmartEntryRow applies −0.3 pt tracking to the selected title drawn outside the list.

**Verification** — Built with `scripts/build-app.sh`. In the minimal fixture, clicked Workspaces at (62, 90), captured its native row, then held the opening with `swift scripts/swipe.swift 62 90 8 0 4 --no-end`. Repeated with Home at (62, 58). Compared bright title pixels at 2× resolution. Native and held Home titles both spanned 71 pixels. Workspaces spanned 152 and 151 pixels respectively. Released each gesture with the swipe script’s end argument.

**Needs human check** — Physical-trackpad feel and nondefault sidebar sizes.

**Note** — The correction applies to selected titles in both focus states.

**Next** — Continue step 2c from FileBuffer.swift and WorkspaceWindowModel using the save and close acceptance check in Current state.

## Step 2b follow-up · Preserve the title-spacing finding

**Request** — Document the selected-title spacing finding for future reference.

**Changed** — Added the measured widths, calibration scope and reproduction method under Sidebar swipes in `.agents/skills/native-editor/SKILL.md`.

**Verification** — Compared the skill entry with the selected-title measurements above and the tracking modifier in SmartEntryRow. `git diff --check` passed.

**Needs human check** — None for this documentation update.

**Note** — The internal SwiftUI typography behavior remains unknown.

**Next** — Continue step 2c from FileBuffer.swift and WorkspaceWindowModel using the save and close acceptance check in Current state.

## Experiment · Shared sidebar row content

**Request** — Try custom row drawing inside the native List in a separate branch.

**Changed** — SmartEntrySidebar.swift defines a single icon/title/detail/badge layout. PopupLayer.swift uses that layout, passing the selection emphasis captured from the sidebar. Removed the overlay-specific letter spacing and label style.

**Verification** — `swift build`, `scripts/test.sh` (72 passed), and `scripts/build-app.sh` succeeded. Launched `open -n build/Pre.app --args -PreSidebarFixture minimal -PreSwipeDebug YES`, clicked Home, and pressed Down to select Workspaces. Compared a resting capture with `swift scripts/swipe.swift 62 90 8 0 4 --no-end`: both titles were 156 pixels wide at 2× and all measured glyph runs shifted together by one pixel. Ended the swipe, clicked the sidebar input and repeated: grey selection and accent icon persisted during the fade. Swiping the unselected Home row opened its popup. Escape dismissed it.

**Needs human check** — Compare the two builds on a physical trackpad and judge row readability with longer titles and badges. Check VoiceOver and nondefault sidebar sizes.

**Note** — The worktree is ../pre-shared-sidebar-rows. The original working copy on main contains the prior documentation edits.

**Next** — Compare this worktree’s signed app against main with the same sidebar fixture, then decide whether to adopt the shared row layout before continuing step 2c.

## Step 2b · Adopt shared sidebar rows

**Request** — Commit the approved experiment, merge it into main and update the project documentation.

**Changed** — Adopted the shared SmartEntryRow from experiment/shared-sidebar-rows. DESIGN.md records the behavior and the native-editor skill records how to verify it. Preserved the earlier native-label measurements as historical evidence.

**Verification** — On the merged tree, `swift build` succeeded, `scripts/test.sh` passed all 72 tests, `scripts/build-app.sh` produced the bundle and `codesign --verify --strict build/Pre.app` succeeded. `git diff MERGE_HEAD -- Sources` was empty before committing, confirming the app sources match the tested experiment.

**Needs human check** — VoiceOver and nondefault sidebar sizes.

**Note** — Both worktrees remain available. The shared row layout is now the baseline on main.

**Next** — Continue step 2c from FileBuffer.swift and WorkspaceWindowModel using the save and close acceptance check in Current state.

## Skills · Aligned with design version 1 and step 2 progress

**Request** — Check whether the skills need updating after the design and progress changes.

**Changed**
- `native-editor` — The description covers the smart-entry sidebar, the unified input box, splits and popups instead of tabs. It points to DESIGN.md and records where placement rules live (`MainAreaLayout`, `MainAreaState`, `SplitGeometry`), what each new entry kind needs, and the `.pre/main-area.json` version. The stale note that `scripts/swipe.swift` never reaches the app now says that later 2b follow-ups drove swipes with it, and how to recover when the debug log stays empty. It also documents the `end` release form, marks the `HSplitView` note as historical, and adds the shared `EntryCard`/`EntryDragPointer` finding.
- `agent-sessions` — Chats are smart entries, not a panel. The skill maps events to badges and separates running from reviewed. It covers one writing run per workspace, review against the pre-run snapshot, a plain-language permission summary before Send, the main folder as working directory, and reference folders passed only through the provider's extra-directory option.
- `process-runner` — Processes belong to the window, run state feeds the badges, and closing live work asks first (an idle terminal closes without asking).
- `build-tasks` — Tasks come only from the main folder's `.pre/tasks.json` and launch from the unified input box and the menus instead of a picker. The skill adds the Edit Tasks and example-file commands, running-build entries, the Exited state, how variables treat reference folders, and links that open as smart entries.
- `source-control` — Git belongs to the main folder only. The skill adds the `Changes` entry, badges and commit entries, keeps Git Changes separate from run review, and says Pre never commits or pushes for an agent or the model.
- New `interface-intelligence` skill — Holds the AFM3 framework findings, which until now were only in this file, plus the model rules from DESIGN.md for step 5. `agent.md` lists it.

**Verification** — Documentation only. Claude Code listed the new and updated skill descriptions mid-session, which confirms discovery through the `.claude/skills` symlink. Checked the skill claims against the code (`EntryCard` in `PopupLayer.swift`, `EntryDragPointer` in `SmartEntrySidebar.swift`, `MainAreaStore.currentVersion`, no remaining `HSplitView`, `swipe.swift`'s `end` usage). `git diff --check` passed.

**Needs human check** — Whether Codex discovers the new skill from `.agents/skills`. Whether the guided-generation proposal in that skill fits the planned design.

**Note** — During this session, uncommitted changes appeared under `Sources/` that this session didn't make: `MainAreaState`, `FileBuffer`, `MainArea`, `MainAreaTree`, `PopupLayer`, `SmartEntrySidebar` and `SwipeController`. They were left untouched.

**Next** — See Current state.

## Step 2b cleanup · Simplify after cards and self-drawn rows

**Request** — Review recent changes for code the popup-style cards and self-drawn sidebar rows make unnecessary, then apply the simplifications.

**Changed**
- `SidebarEntryRow` reports whether the List draws its selection with the accent fill (`\.backgroundProminence`) as `SwipeController.emphasizedRow`. Popups copy that value. This replaces `sidebarHasFocus(at:)`, which found the window's focused view and hit-tested its scroll view.
- `PopupMetrics.cornerRadius` (14) is now shared by `EntryCard` and the pane focus border and drop clip in `MainAreaTree`.
- The drop highlight uses `CGRect.divided` through `MainAreaLayout.Edge.rectEdge`. `ViewLeaf.dropFill` is the single source for the highlight color.
- The split animation is `Motion.layout`.
- Removed `MainAreaLayout.Location.targetView`, a duplicate of `view`.
- Updated the outdated doc comments on `MainArea` and `TextEditorView`.
- The native-editor skill records the swipe distance and focus setup needed for held-frame checks.

**Verification** — `swift build`, `scripts/test.sh` (72 passed) and `scripts/build-app.sh` succeeded. Sidebar-focused case: in `open -n build/Pre.app --args -PreSidebarFixture minimal -PreSwipeDebug YES`, ran `swift scripts/pointer.swift click 62 58`, then `swift scripts/swipe.swift 62 58 32 0 8 --no-end`. The held frame showed the accent fill fading behind a white Home icon and title. Pane-focused case: launched with `-PreSidebarFixture workspace`, opened `/tmp/prefolders/Alpha` with ⌘O and ⇧⌘G, and confirmed the Workspaces selection was grey at rest. Ran `swift scripts/pointer.swift click 850 600` inside Tokens.swift, then `swift scripts/swipe.swift 62 165 32 0 8 --no-end`. The held frame showed a grey fill, an accent icon and a label-colored title. Released each gesture with `end`. An 8-point swipe never opened the popup, and in the minimal fixture clicking a placeholder pane left the selection blue.

**Needs human check** — On a physical trackpad, the start of a swipe in both focus states.

**Note** — Holding a file's popup leaves its pane empty while the popup shows the text, because the buffer's scroll view has one owner at a time. Step 2d (one place at a time) addresses this. Not done from the review: one entry lookup on the model instead of `list.entry(id:)` plus `model.entry(id:)`, a row-image drag preview, and removing `SidebarSeparator` once the divider is decided.

**Next** — Continue step 2c from FileBuffer.swift and WorkspaceWindowModel using the save and close acceptance check in Current state.

## Step 2b follow-up · One drop zone on an entry's own view

**Request** — Dragging an entry from the sidebar to its own view should show only one drop zone.

**Changed** — `DropZone.zone(dragging:over:in:at:size:)` in `Sources/EditorCore/MainAreaState.swift` returns `.replace` when the view already shows the dragged entry, so edge bands aren't offered (a drop there only focused it anyway). `ViewDropDelegate` in `Sources/Pre/MainAreaTree.swift` reads the dragged entry ID synchronously from `NSPasteboard(name: .drag)`, because `DropInfo` item providers load too late for the hover highlight. Test `anEntrysOwnViewIsOneZone`.

**Verification** — `swift build`; `scripts/test.sh` passed 73 tests. In `build/Pre.app` with `-PreSidebarFixture minimal` (Home shown): `swift scripts/pointer.swift drag 81 88 1070 275 --no-up` (Workspaces row to Home's right edge) highlighted the right half; `swift scripts/pointer.swift drag 81 51 1070 275 --no-up` (Home row to its own right edge) highlighted the whole view, and releasing left the single Home view unchanged (`build/screenshots/own-drop-1.png`…`-3.png`).

**Needs human check** — The same with a real trackpad drag, and dragging a pane header onto its own view.

**Note** — In-app drags can read their payload from `NSPasteboard(name: .drag)` during `dropUpdated`.

**Next** — Unchanged: Step 2c, saving and closing (see Current state).


## Step 2c · Saving and closing

**Request** — Proceed to the next step (2c: save, edited indicator, and close prompts).

**Changed**
- `Sources/EditorCore/UnsavedChanges.swift` — `SavedState` (dirty means the text differs from the saved text, so undoing back to it is clean), `TextFile` (UTF-8 read, atomic write), and `UnsavedChanges` (`needsDecision(closing:in:unsaved:)` and the alert wording for a view, a window or the app). Tests in `Tests/EditorCoreTests/UnsavedChangesTests.swift`.
- `Sources/Pre/FileBuffer.swift` — Tracks dirty state from `NSTextStorage` edits, and adds `save()` and `revert()` (Don't Save reloads from disk). Each buffer has its own `UndoManager` through `undoManager(for:)`, so ⌘Z stays within one file and revert clears only its history.
- `Sources/Pre/UnsavedChangesUI.swift` — Save (the focused text view's buffer, else the focused view's file), sheets in the system button order (Save, Don't Save ⌘D, Cancel Esc), `WindowCloseGuard` (sits in front of SwiftUI's window delegate and forwards everything else), and `PreAppDelegate.applicationShouldTerminate` (one app-modal prompt for all windows).
- `WorkspaceWindowModel` publishes `unsavedEntries` and sets `window.isDocumentEdited`; the sidebar adds the `.unsaved` badge to file rows. The pane × and View › Close View go through `requestCloseView`. `WorkspaceRegistry.windows` lists open windows for quitting. File › Save (⌘S) is `SaveCommands`, added after `.saveItem`.

**Verification** — `scripts/test.sh` passed 78 tests; `scripts/build-app.sh` succeeded. In `build/Pre.app`, opened `/tmp/prefolders/Alpha` (Home's recent link) with Lexer.swift in its only pane, and typed through System Events:
- Typing shows the dot on Lexer.swift's row and the edited dot in the close button (`build/screenshots/save-2.png`). ⌘Z back to the saved text clears both (`save-3.png`).
- ⌘S wrote the file (`tail -1` printed `}// saved`, `xxd` showed plain UTF-8) and cleared both (`save-4.png`).
- View › Close View on the dirty file showed the sheet "Do you want to save the changes you made to Lexer.swift?" with Save, Don't Save and Cancel. Esc kept the view. ⌘D closed it, cleared the badge and dot, and left the file on disk unchanged. Reopening the row showed the reverted text. The pane × shows the same sheet.
- ⌘W on the window with an unsaved file showed the same sheet; Esc kept the window.
- ⌘Q showed the app-modal prompt. Esc kept the app running with the file unchanged; Return (Save) wrote `}// saved y z` and quit; ⌘D quit without writing. An AppleScript `quit app "Pre"` also waits on the prompt.
- Restored Lexer.swift from a copy afterwards.

**Needs human check** — The same with real typing and clicks, including a multi-file "Save All" prompt (only the single-file wording was seen in the app; the plural wording is unit-tested), a failed save (for example a read-only file) showing its error, and ⌘S with keyboard focus in another window.

**Note**
- `CommandGroup(replacing: .saveItem)` also removes File › Close and Close All, which leaves ⌘W dead. Add Save with `after: .saveItem`.
- `scripts/capture-window.sh` captures only the main window, so sheets don't appear in its images. Query them through System Events (`count of sheets of window "Alpha"`) or take a full `screencapture -x`.
- If another app comes to the front, `scripts/pointer.swift` clicks land in that app. Run `tell application "Pre" to activate` first.
- One unexplained event in an early run: the file was saved during a quit with no prompt seen. It happened before the ⌘W fix and couldn't be reproduced afterwards (the same × → Esc → AppleScript quit sequence then waited on the prompt). Watch for it.
- Editing a file in a popup still has no save path except ⌘S while its text view has focus. That is step 2d.
- Windows ask only about files with unsaved edits. Closing a view of a clean file never asks, and a buffer outlives its view until the window closes.

**Next** — See Current state (step 2d).

## Step 2c follow-up · Save All, ⌘W and ⌘Z

**Request** — Save All doesn't work. ⌘W doesn't close the view, and sometimes closes the whole window even with several views. ⌘Z sometimes doesn't work.

**Cause and change**
- *Save All* — The window-close prompt saved the files but left the window open. The close was requested from inside the sheet's completion handler, while the sheet was still attached, and a window with a sheet refuses to close. Don't Save had the same bug. `WindowCloseGuard` now closes on the next run-loop turn. Also added File › Save All (⌥⌘S, `saveAll()`).
- *⌘W* — ⌘W was the standard File › Close, which always closes the window. `CloseAndSaveCommands` (in `WorkspaceCommands.swift`) replaces `.saveItem` with Close View (⌘W) and Close Window (⇧⌘W), then Save and Save All. ⌘W closes an open popup first, then the focused view (asking about unsaved edits), and closes the window only once no view is left. The item's title follows that state. Other windows (alerts) get a plain `performClose`. View › Close View is gone, and `ViewCommands` became `SplitSides` (used only by the row context menu). `SwipeController` is now also a focused scene object.
- *⌘Z* — Each file has its own undo manager (step 2c). After a click on a sidebar row, the sidebar List has keyboard focus, and SwiftUI's hosting view gives it its own empty undo manager, so Undo was disabled. That responder never asks the window delegate: a `windowWillReturnUndoManager` hook was never called. `UndoCommands` replaces Edit › Undo/Redo. With a text view focused, it sends the standard `undo:`/`redo:`. Otherwise it undoes in the focused view's file (`unfocusedUndoBuffer`) and beeps when there is nothing to undo.

**Verification** — `scripts/test.sh` passed 78 tests; `scripts/build-app.sh` succeeded. In `build/Pre.app` with `/tmp/prefolders/Alpha` and three views (Tokens, Lexer, Package):
- Edit › Undo was disabled after a sidebar click before the fix (`enabled of menu item 1 of menu "Edit"` → false). After the fix: typed " A B" in Tokens, and ⌘Z in the editor removed it. Clicked the Tokens row, then ⇧⌘Z restored it with the unsaved dot, and ⌘Z with sidebar focus removed it again and cleared the dot.
- ⌘W three times closed Tokens, then Lexer, then Package, one view each. The window stayed open and File's item then read Close Window.
- Two unsaved files and ⇧⌘W showed "Do you want to save the changes to 2 files before closing this window?" with Save All / Don't Save / Cancel. Return wrote both files (`tail -1` showed ` M1` and ` M2`), and the window closed. With one file, Save also closed the window.
- Save All from ⌘Q had already worked before this fix (` T1` and ` L2` written).
- Restored Tokens.swift, Lexer.swift (keeping your own edits from before: `}d` and `separato r`) and `.pre/main-area.json` (three views) afterwards.

**Needs human check** — ⌘Z in the unified input box (it takes the standard path), ⌘W while a popup is open, and the Undo menu title. It now always reads "Undo", not "Undo Typing", because the replaced items can't follow the undo stack.

**Note** — Replacing `.saveItem` removes Close and Close All, which is now intended. Close Window takes their place. Undo/Redo stay enabled in Pre windows and beep when there's nothing to undo.

**Next** — See Current state (step 2d).

## Planning change · Workspaces replaced by Worktrees

**Request** — Commit step 2c. Workspaces aren't that useful and should be replaced by worktrees, which have relatively low priority.

**Changed**
- Committed step 2c as `9f08e3e`.
- `DESIGN.md` — Revision note. The Worktrees persistent entry (Proposed, lower priority) replaces Workspaces in §3, the sketch, the main-area section, input-box creation and open question 6.
- `PLAN.md` — Removed Workspaces save/restore from step 2 and its check, and "create workspaces" from step 5. Added step 17, Worktrees (lower priority, scope to be agreed first).
- Code — Removed the `Workspaces` entry and its `.workspaces` kind. A window without a folder shows only Home, and a folder window shows its folders. The minimal fixture's second row is now Changes, so the swipe coordinates in the skill still apply. Restoring `.pre/main-area.json` now drops views whose entry no longer resolves (for example an old Workspaces view); file views are always kept.

**Verification** — `swift build`, `scripts/test.sh` (78 passed) and `scripts/build-app.sh` succeeded. Not checked in the app: the human was using a running Pre during this change, so the new bundle wasn't launched. An `open build/Pre.app` brought the running copy forward, and one click landed in its Tokens.swift editor.

**Needs human check** — After relaunching the new build: the sidebar has no Workspaces row (no folder: Home only; Alpha: Alpha plus files), and a layout that showed Workspaces restores without an empty "View" pane.

**Note** — Older entries mention Workspaces and the step 2f plan; they are history. Split proportions were meant to be saved with Workspaces. They are still kept only for the session and have no step yet.

**Next** — See Current state (step 2d).

## Fix · Sidebar separator missing at rest

**Request** — The separator between persistent and other entries is no longer visible, but it shows while scrolling. It was still missing after two fixes.

**Cause (measured)** — The overlay's visibility check hid the line. The sidebar List's frame already starts below the toolbar (`minY` 40 in the window), yet its proxy still reports the toolbar as a 40 pt top inset. The check measured from the frame's top and then required clearing the inset as well, so a line within 40 pt of the list's top was hidden. With Workspaces gone, only one folder row sits above the line (y = 37.9 pt relative). Pulling the list down moved it past 40, which is why it showed while scrolling. Logged with `-PreSwipeDebug YES`: `upper=65.25 lower=90.5 y=37.875 minY=40.0 top=40.0 visible=false`.

**Changed** — `SeparatorLineOverlay` in `Sources/Pre/SmartEntrySidebar.swift` compares the line's window y against `max(frame.minY, safeAreaInsets.top)`, the toolbar's bottom counted once. Removed the two earlier guesses (`RowEdge` reports, and clearing only the reporting row's edge) at the human's request, after they confirmed the fix.

**Verification** — `scripts/build-app.sh`, `scripts/test.sh` (78 passed). In `build/Pre.app` (no other copy running), opened Alpha from Home. The line showed between Alpha and Package.swift at rest (`build/screenshots/separator.png`). Added Beta with ⌥⌘O: the line moved under Beta (`separator-ref.png`). Removed Beta via the row's Remove Reference: the line stayed under Alpha (`separator-unref.png`). `.pre/references.json` is back to empty.

The human confirmed the line in their own run. With the guesses removed, `scripts/test.sh` passed 78 tests and `scripts/build-app.sh` succeeded. The app wasn't relaunched, because the human's Pre was running.

**Needs human check** — The line with the final build (guesses removed), at rest after opening Alpha. Scrolling the sidebar so the line passes under the toolbar: it should disappear as it reaches the toolbar's bottom edge, not 40 pt below it.

**Note** — Earlier in this fix, a ⌘N meant for a second copy (`open -n`) opened an empty window in the human's running Pre. Don't drive the UI while the human's Pre is running.

**Next** — See Current state (step 2d).

## Step 2d · One place at a time, popups with real content

**Request** — Proceed (Next from Current state: step 2d).

**Changed**
- `Sources/EditorCore/MainAreaState.swift` — `MainAreaState.popup` (not saved; `CodingKeys` leave it out). `openPopup(_:)` closes the entry's view, if any, and keeps the layout from before and after. `closePopup()` restores the earlier layout exactly (same view IDs, entry focused) when nothing changed while the popup was open; otherwise it uses location memory, then the kind's default. Opening the popup's entry in a view (click, drop, menu) ends the popup. A second popup sends the first back. `activeEntry` is the popup's entry, else the focused view's. `withPopupClosed` is what gets saved, so quitting with a popup open keeps the file in its pane.
- `Tests/EditorCoreTests/PopupPlaceTests.swift` — 8 tests for these rules.
- `Sources/Pre/SwipeController.swift` — `popupOpened` and `popupClosed` callbacks. They fire when a popup is created (as a right swipe starts, or from Open as Popup) and when it is dismissed, including when a swipe is cancelled, which returns the pane.
- `Sources/Pre/WorkspaceWindow.swift` — `popupOpened`/`popupClosed` on the model. The selection stays on the popup's entry and follows it back to its pane. Saves `area.withPopupClosed`. When the model ends the popup, the visual popup is dismissed (the `onChange` sits on the detail column, because adding it to the window body made the type checker time out).
- `Sources/Pre/UnsavedChangesUI.swift` — `activeBuffer` (⌘S, ⌘Z from the sidebar) uses `area.activeEntry`.
- `Sources/Pre/FileBuffer.swift` — `FillView` ownership. The container that joined the window last claims the scroll view. A layout pass only takes it back if its holder has left the window. A container that leaves while it owns the view hands it to another live container (weak `NSHashTable` registry).

**Verification** — `swift build`; `scripts/test.sh` passed 86 tests. In `build/Pre.app` (I quit the human's running copy with their OK), opened `/tmp/prefolders/Alpha` with a hand-written layout, Tokens.swift | Lexer.swift:
- `swift scripts/swipe.swift 76 165 120 0 12` on the Lexer row: the popup showed Lexer's text, and Tokens took the whole main area (`build/screenshots/2d-popup.png`).
- Clicked in the popup and typed: the text appeared and the close button showed the edited dot. ⌘S wrote it to disk (checked with `tail`).
- Typed again, then Escape: Lexer came back to the right half, focused, with the unsaved badge. The first build showed that pane blank, because nothing handed the scroll view back. The FillView handback fixed it (`2d-returned2.png`).
- A 40 pt swipe (cancelled) left the split intact (`2d-cancel.png`). ⌘S with the pane clicked saved.
- Context menu Open as Popup, then ⌘W: same round trip (`2d-menu.png`, `2d-menu-closed.png`).
- Restored Lexer.swift and `.pre/main-area.json` in Alpha afterwards.

**Needs human check** — How it feels on a real trackpad: the pane collapsing as the swipe starts and springing back on a cancel. While the popup shrinks back on close, its content goes blank, because the returning pane already holds the text view. It fades with the card, but judge whether that reads well. Also check a sole pane, which empties the main area while its popup is open.

**Note** — The pane leaves as soon as a swipe begins, not when the popup commits, so the text view always has exactly one owner. Exact restore depends on the layout being unchanged while the popup is open, which is normal because clicking outside the popup closes it. Divider fractions survive only on the exact-restore path (same view IDs).

**Next** — See Current state (step 2e).

## Step 2d revision · Dismiss closes, expand returns

**Request** — Dismissing a popup that came from a view shouldn't send it back to its old location; it should close. Give every popup an expand button that turns it into a view. For a popup that came from a view, expanding puts it back where it was.

**Changed**
- `MainAreaState` — `closePopup()` now just closes. `expandPopup()` restores the exact earlier layout (same view IDs) if nothing changed. Otherwise, or for an entry that wasn't in a view, it opens where a click on the row would. `cancelPopup()` returns an entry that came from a view, for a right swipe let go before the popup opened (which never really opened a popup). A second popup closes the first. `withPopupClosed` is gone; the popup simply isn't saved. Tests are in `PopupPlaceTests` (89 tests in total).
- `SwipeController` — `popupDismissed(cancelled:)` and `popupExpanded(mainAreaFrame:)` callbacks. `expandPopup()` grows the card into the view's frame and fades it over 0.2 s (`Motion.layoutDuration`), then removes it. The view under it already holds the text.
- `WorkspaceWindowModel` — `popupDismissed` moves the selection to the focused view. `expandPopup` returns the pane frame from `SplitGeometry`, assuming even splits.
- `PopupLayer` — expand button (`arrow.up.left.and.arrow.down.right`, "Expand to View") before the close button, on popups only.
- `WorkspaceCommands` — File › Expand Popup to View, ⌘Return, enabled while a popup is open.

**Verification** — `scripts/test.sh` passed 89 tests; `scripts/build-app.sh`. In `build/Pre.app`, I quit the human's copy with their OK and opened Alpha from Home with Tokens | Lexer.
- Right swipe on Lexer, then the expand button: Lexer returned to the right half, focused (`build/screenshots/2d2-expanded.png`).
- Swipe, then Escape: Tokens filled the area, Lexer's row returned unselected and the Tokens row was selected (`2d2-closed.png`).
- A click on the Lexer row reopened it on the right. A 40 pt cancelled swipe left it there (`2d2-click-cancel.png`).
- Popup of Package.swift (not in a view), then ⌘Return: it opened where a click opens it, replacing the focused right view (`2d2-expand-new.png`).
- Alpha's `.pre/main-area.json` was restored afterwards.

**Needs human check** — How the expand animation looks (card grows into the view and fades); whether ⌘Return is the right shortcut; and the earlier trackpad checks from step 2d.

**Note** — Halfway through, `scripts/` turned up moved into `build/scripts/`, identical to HEAD. The human called it an accident and it was moved back. If divider positions were dragged this session, the expand card can aim at a frame slightly off the real one, because `DividerSizes` lives in the view. It fades as it lands, so this is minor.

**Next** — See Current state (step 2e).

## Fix · Flicking a popup closed lagged

**Request** — Committed step 2d (`e298add`). Then: a quick left flick to dismiss a popup lags briefly, while a slow drag left stays smooth.

**Cause (measured)** — With `-PreSwipeDebug YES`, each flick produced two dismissals. The swipe's own dismissal carries the release speed. It also clears the model's popup, and the window's "model ended the popup" `onChange` then called `dismissPopup()` a second time with a plain spring. That restarted the shrink from rest, so the flick lost its speed. A slow release has almost no speed to lose, which is why it looked smooth.

**Changed** — `SwipeController.Popup.isDismissing`: `dismissPopup` runs once per popup, and `isPresented` is false while dismissing. The `onChange` in `WorkspaceWindow.popupEntryChanged` skips a popup that is already dismissing. `dismissPopup` logs `dismiss rate=… cancelled=…` under `-PreSwipeDebug YES`. `AGENTS.md` and the native-editor skill now record the human's standing permission to quit their running Pre before driving the app.

**Verification** — `scripts/test.sh` passed 89 tests; `scripts/build-app.sh`. In the app with Alpha: two cycles of a right swipe on Lexer, then a 4-step flick (`swift scripts/swipe.swift 1100 800 -160 0 4`). The log shows one `dismiss rate=-9.4… cancelled=false` per flick, where there were two before. Escape still closes (`dismiss rate=0.0`).

**Needs human check** — The flick on a real trackpad.

**Next** — See Current state (step 2e).


## Housekeeping · AGENTS.md is the instructions file

**Request** — Rename agent.md to AGENTS.md and commit.

**Changed** — `git mv agent.md AGENTS.md`. `CLAUDE.md` is now a symlink to `AGENTS.md`. Current state and the flick-fix entry say AGENTS.md; older log entries still say agent.md and are history.

**Verification** — `ls -la` shows `CLAUDE.md -> AGENTS.md`; PLAN.md step 1 was the only other reference and now says AGENTS.md.

**Next** — See Current state (step 2e).

## Branch trial · Shared popup and pane container

**Request** — Keep existing behavior and try a continuous popup-to-pane transform on a separate branch.

**Changed** — On `refactor/shared-popup-container`, MainAreaTree draws panes and the popup in one window-wide ForEach keyed by entry ID. WorkspaceWindow reports the detail column bounds. Expand changes the existing card’s frame using the live split layout and retained divider fraction. Sidebar swipe hit-testing reads the mounted EntryDragPointer views because the old geometry cache was empty in a newly opened workspace.

**Verification** — `swift build`, `scripts/test.sh` (89 passed), `scripts/build-app.sh`. Used a disposable two-file workspace. Dragged the divider off center, edited the right file, scrolled to its end and used Open as Popup and the Expand button. The off-center split, dirty badge and visible lines returned. After the row lookup fix, `swift scripts/swipe.swift 74 134 140 0 12` opened the right file at its row. Selected text in the popup, clicked Expand, typed and saved. The replacement appeared at the selection in Right.txt. Repeated the swipe and expanded with ⌘Return. In a slowed launch (`-PreAnimationScale 6`), `swift scripts/pointer.swift drag 670 400 490 400`, the same swipe, then `swift scripts/pointer.swift click 770 134` showed live text between the floating and docked frames.

**Needs human check** — Judge the normal-speed animation and the opening and dismissal feel on a physical trackpad. Reduce Motion was not exercised on this Mac.

**Note** — The branch trial retains the existing placement rules and saved layout format.

**Next** — Try the branch at normal speed as described in Current state. Step 2e remains queued.

## Design update · Gestures between sidebar, popup and view

**Request and changes** — DESIGN.md §2 defines the swipe direction and starting surface for each transition. PLAN.md points to these rules. Sidebar close and undo remain queued.

**Verification** — Read the transitions in both directions and checked the sidebar close, undo and view-body navigation rules. Ran `git diff --check`.

**Needs human check** — Normal-speed motion and physical trackpad feel in the shared-container branch trial.

**Note** — This is a design decision. The new gesture routing is pending implementation. Blank area means the exposed popup backdrop, including the popup’s empty sidebar slot.

**Next** — Implement DESIGN.md §2 starting in SwipeController and verify the transitions listed in Current state.

## Shared container · Implement popup gesture routing

**Request** — Implement the sidebar, title bar and backdrop transitions. Any point in the window outside the popup counts, including another pane or sidebar entry.

**Changes** — SwipeTracker.swift defines touch-down targets, SwipeController tracks direction and cancellation, and MainAreaTree interpolates the live card toward its projected split frame. MainAreaState restores prior focus when a pane swipe is cancelled. Updated DESIGN.md, the native-editor skill and regression coverage in SwipeTrackerTests and PopupPlaceTests.

**Verification** — `swift build`, `scripts/test.sh` (90 passed), `scripts/build-app.sh`, and `git diff --check`. Opened the disposable two-file PreCards workspace. With `swift scripts/swipe.swift X Y DX 0 12`, right 120 at (75,134) left the open file in its pane. Left 120 at (810,72) floated it. Right 120 at (75,101), over another sidebar entry, restored its split. On the popup title (500,135), left minimized and right expanded. After minimizing, right on the sidebar row reopened the popup. Left at (280,360) over the other pane minimized the floating file. A horizontal swipe inside popup text left the popup open. With the left pane focused, a short left swipe of 28 points on the right pane title restored the exact persisted layout including focus (verified with `cmp`).

**Needs human check** — Physical trackpad feel and Reduce Motion. One synthetic backdrop swipe immediately following a popup-body scroll needed repeating.

**Note** — A swipe keeps the target where it began. Minimizing keeps the sidebar entry and buffer available.

**Next** — Continue Step 2e in Current state, the separate sidebar close and undo action.

## Keep the sidebar entry visible in popup mode

**Request** — Commit the gesture routing first, then keep the entry visible across presentation stages.

**Changes** — Committed gesture routing as `5fd7fc4`. Removed popup-specific row opacity and highlight suppression from SmartEntrySidebar and WorkspaceWindow. Updated DESIGN.md §2.

**Verification** — `swift build`, `scripts/test.sh` (90 passed), `scripts/build-app.sh`. In the signed app, `swift scripts/swipe.swift 810 72 -120 0 12` floated Right.txt. A window capture showed the selected Right.txt row and popup simultaneously. Minimized with a left swipe outside and reopened with `swift scripts/swipe.swift 65 134 120 0 12`; the row stayed in place beneath the floating card.

**Needs human check** — Physical trackpad feel remains pending from the gesture step.

**Note** — Popup placement still follows the pointer and can overlap the sidebar.

**Next** — Continue step 2e in Current state.

## Popup sidebar highlight

**Request** — Commit the visible sidebar entry change first, then keep the popup highlight gray and make its color transition quick and smooth.

**Changes** — Committed row visibility as `d9e2af2`. WorkspaceWindow displays the active popup as the selected sidebar entry. SidebarEntryRow fades its system gray background and foreground colors over 140 ms. The floating row label uses the same neutral styling.

**Verification** — `swift build`, `scripts/test.sh` (90 passed), `scripts/build-app.sh`. Launched the signed bundle with `-PreSidebarFixture minimal`. Clicked Home with `swift scripts/pointer.swift click 62 58`, swiped its pane title with `swift scripts/swipe.swift 650 72 -120 0 12`, then expanded with `swift scripts/swipe.swift 62 58 120 0 12`. Window captures showed the same Home row change from accent to gray and back to accent. Swiping the previously unselected Changes row right moved the gray highlight to Changes.

**Needs human check** — Judge transition timing at normal speed and the appearance in light mode. Visual verification used dark mode.

**Note** — Popup selection is presented separately from pane focus so showing a gray row does not open that entry in a pane.

**Next** — Continue Step 2e in Current state.

## Branch review fixes · Shared popup container

**Request** — Review `refactor/shared-popup-container` and fix all major and medium findings.

**Changed**
- `Sources/Pre/MainAreaTree.swift` — Guard `controller.mainAreaFrame.insetBy(dx: 10, dy: 10)` against `CGRect.null` before measurement or in tiny windows (`innerArea`). Scale the dimming backdrop and `EntryCard` shadow smoothly via `popup.floatFraction` / `paneFraction`. Hide `PopupRowLabel` when no sidebar row is mounted (`hasRowSource`). Under Reduce Motion, keep a pane-originated swipe at its pane frame while tracking instead of teleporting mid-gesture. Use `uniquingKeysWith:` when reporting `paneFrames`.
- `Sources/Pre/PopupLayer.swift` — Interpolate `EntryCard` shadow smoothly between docked pane and floating popup via `paneFraction`.
- `Sources/Pre/SwipeController.swift` — Give `Popup` a per-instance `UUID`, `hasRowSource`, `startedFromPane`, and `floatFraction`. Fallback `sourceFrame` to `targetFrame` when the sidebar row is offscreen/collapsed in both `trackPaneTitle` and `dismissPopup`. Add haptic feedback and release velocity (`paneRate`) on pane-title swipes. Make `presentPopup` idempotent for the already-open popup and float directly from the pane when invoked on an open pane. Add `clearPopup()` / `endPopupIfShownInLayout(_:)` so opening a floating or dismissing entry into a pane hands off cleanly without a 420 ms hidden-pane hole.
- `Sources/Pre/WorkspaceWindow.swift`, `Sources/Pre/WorkspaceCommands.swift`, `Sources/Pre/SmartEntrySidebar.swift` — Keep native `List` selection only when the popup came from the already-selected row so unselected rows fade cleanly to gray without flashing accent blue. Block non-Escape/non-shortcut sidebar key presses while a popup is open so arrow keys don't paint a stale highlight or switch background panes. Route `GoCommands` and `showHome()` through `WorkspaceWindowModel.open(_:)` so `Go` expands a floating entry or dismisses an unrelated popup.
- `Tests/EditorCoreTests/SwipeTrackerTests.swift` — Expanded `CardSwipeTarget` coverage to multi-pane headers, exact `headerHeight` boundaries, sidebar-only rows (`hasPane: false`), and blank sidebar areas (`row == nil`).

**Verification** — `swift build`, `scripts/test.sh` (90 tests in 13 suites passed), `scripts/build-app.sh`, and `git diff --check`. In the signed `build/Pre.app` (`-PreSidebarFixture minimal`): clicked Home (accent blue), held a 32 pt right swipe on unselected Changes (confirmed gray fade with no accent-blue flash), opened Changes popup, pressed Down and Up arrows (confirmed sidebar stayed clean and background pane stayed Home), pressed Escape (dismissed popup and restored accent-blue Home), reopened Changes popup and pressed `⌘1` (expanded into pane), floated Home with a partial and full pane-title left swipe (confirmed smooth partial scrim, then `⇧⌘H` expanded floated Home and `⌘1` dismissed floated Home while opening Changes), collapsed sidebar (`⌃⌘S`), floated Changes, and dismissed with `⌘W` (stayed centered and dismissed cleanly in place).

**Needs human check** — Physical trackpad feel, light mode and non-default macOS Sidebar Icon Size (Small/Large) appearance, and Reduce Motion toggle on this Mac.

**Note** — Uncommitted on `refactor/shared-popup-container` per AGENTS.md (commit only when asked). Temporary verification captures under `build/screenshots/review-fixes/` are gitignored.

**Next** — Continue Step 2e in Current state (or commit `refactor/shared-popup-container` first if ready).

## Popup placement beside sidebar entry

**Request** — Keep left-swipe on a pane title bar opening a popup, and move the popup location closer to its sidebar entry.

**Changed**
- `Sources/EditorCore/PopupPlacement.swift` — Added `PopupPlacement.anchor(forRow:trailingPadding:)` (default `trailingPadding = 12`, which with `pointerGap = 4` places the popup's leading edge at `row.maxX + 16`, right beside the sidebar row's trailing edge at `row.midY` without overlapping the sidebar label).
- `Sources/Pre/SwipeController.swift` — Updated `anchor(for:)` to delegate to `PopupPlacement.anchor(forRow:)` instead of using `window.mouseLocationOutsideOfEventStream.x`, so popups opened from a pane-title left swipe, a sidebar right swipe, or the context menu all open immediately beside their sidebar entry (and keep the centered fallback when no sidebar row is visible).
- `Tests/EditorCoreTests/PopupPlacementTests.swift` — Added `rowAnchorPlacesPopupBesideSidebarEntry` and `rowAnchorStillClampsInNarrowWindow`.

**Verification** — `swift build`, `scripts/test.sh` (92 tests in 13 suites passed), `scripts/build-app.sh`, and `git diff --check`. In the signed `build/Pre.app`: with `-PreSidebarFixture minimal`, opened `Home` (from its open pane) and `Changes` (from its sidebar row) via `Open as Popup` (`presentPopup` uses the same `anchor(for:)` as pane-title and sidebar swipes), expanded `Home` back with `⌘Return`, and dismissed `Changes` with `Escape`; with `-PreSidebarFixture midTask`, opened mid-list `Lexer.swift` as a popup. Window captures (`build/screenshots/popup-location/`) confirmed each popup sits flush along the sidebar divider right next to its gray-highlighted sidebar entry with its header aligned to the row's vertical center and zero overlap on the sidebar label. Note: synthetic continuous scroll events via `scripts/swipe.swift` were intercepted during this test run by the user's running `Paperi.app` event tap (`CGGetEventTapList`), so physical trackpad swipes still need human confirmation.

**Needs human check** — Confirm physical trackpad feel when left-swiping a pane title bar into the sidebar-adjacent popup and right-swiping a sidebar entry into the popup, including spacing at different sidebar widths and light mode.

**Note** — Uncommitted on `refactor/shared-popup-container` (above `00b32fa`) per AGENTS.md. Temporary verification captures under `build/screenshots/popup-location/` are gitignored.

**Next** — Continue Step 2e in Current state (or commit the popup placement change first if ready).

## Mirrored popup placement for pane-title left swipes

**Request** — Popup from left swipe still felt unnatural when anchored to the sidebar; mirror the right-swipe logic so the popup's top-right corner opens close to the mouse, clamped to the window border.

**Changed**
- `Sources/EditorCore/PopupPlacement.swift` — Added `PopupPlacement.Edge` (`.leading` / `.trailing`) to `PopupPlacement.frame(size:pointer:bounds:headerHeight:edge:pointerGap:margin:)`. `.leading` keeps the top-left corner at `pointer.x + pointerGap`; `.trailing` mirrors it with the top-right corner at `pointer.x - pointerGap` (`left = pointer.x - pointerGap - width`), both clamped to `bounds` inset by `margin` (and guarding negative dimensions on tiny bounds). Removed the intermediate `anchor(forRow:)` helper.
- `Sources/Pre/SwipeController.swift` — Capture `gestureOrigin` on scroll `.began`, keep `.leading` anchoring at `(pointer.x, row.midY)` for sidebar right swipes and `presentPopup`, and use `.trailing` anchoring at `(pointer.x, pane.minY + headerHeight / 2)` for pane-title left swipes (`paneAnchor(for:)`).
- `Tests/EditorCoreTests/PopupPlacementTests.swift` — Added `trailingEdgeMirrorsLeadingEdgeJustLeftOfPointer`, `trailingEdgeClampsToLeftAndRightWindowBorders`, and `trailingEdgeClampsVerticallyAtTopAndBottomBorders`.

**Verification** — `swift build`, `scripts/test.sh` (93 tests in 13 suites passed), `scripts/build-app.sh`, and `git diff --check`. In the signed `build/Pre.app` (`-PreSidebarFixture minimal`) with `swift scripts/swipe.swift`: left swipe on `Home` title bar at `(980, 72)` placed the top-right corner at `x = 976` (leading edge flush with sidebar); left swipe at `(450, 72)` clamped cleanly 8 pt inside the left window border (`x = 8..768`); left swipe at `(1220, 72)` placed the top-right corner at `x = 1216`; immediate follow-up right swipe at `(1220, 72)` expanded back into the pane and a double left swipe minimized into the sidebar without moving the cursor; right swipe on `Changes` at `(80, 90)` mirrored it with the top-left corner at `x = 84`. Captures saved in gitignored `build/screenshots/mirror-swipe/`.

**Needs human check** — Confirm physical trackpad feel when left-swiping panes at different horizontal positions and in splits (including bottom splits).

**Note** — Committed on `refactor/shared-popup-container` and merged into `main`.

**Next** — Continue Step 2e in Current state.

## Sidebar icon clearance & view minimize button

**Request** — Keep left-swipe (and right-swipe) popups from covering the left sidebar icons, and add a minimize (`−`) button left of Close (`×`) in views that minimizes directly to the sidebar without closing unsaved edits.

**Changed**
- `Sources/EditorCore/PopupPlacement.swift` — Added `PopupPlacement.bounds(forMainArea:sidebarIconTrailingEdge:)` so popup horizontal clamping keeps the sidebar's icon column uncovered whenever the sidebar is shown (`mainArea.minX > 0`), and spans the full window when collapsed (`mainArea.minX == 0`).
- `Sources/Pre/PopupLayer.swift` — Added `minimize: (() -> Void)?` to `EntryCard`, rendered with `Image(systemName: "minus")` (`"Minimize to Sidebar"`) immediately left of the `×` Close button in views; added `PopupMetrics.sidebarIconWidth = 24`.
- `Sources/Pre/SwipeController.swift` — Used `PopupPlacement.bounds(forMainArea:sidebarIconTrailingEdge:)` in `targetFrame(for:)`. Added `Popup.fixedTarget` (keeping `floatFraction == 0` so no dimming scrim flashes) and `minimizeView(_:)` to shrink an open view smoothly from its pane frame into its sidebar row without prompting or closing its buffer.
- `Sources/Pre/MainAreaTree.swift` — Wired `minimize` on docked views (`ViewLeaf`), kept view header/shadow styling consistent during direct minimize (`isFloatingPopup`), and allowed sibling views to stay interactive while a minimize animation finishes.
- `Tests/EditorCoreTests/PopupPlacementTests.swift` — Added `sidebarBoundsKeepLeftIconsUncoveredForBothSwipeDirections` and `collapsedSidebarBoundsSpanFullWindowWidth`.

**Verification** — `swift build`, `scripts/test.sh` (95 tests in 13 suites passed), `scripts/build-app.sh`, and `git diff --check`. In the signed `build/Pre.app` (`-PreSidebarFixture minimal`): confirmed `−` appears left of `×` in the `Home` view header; left-swiping `Home` at `(450, 72)` and right-swiping `Changes` over its icon at `(24, 90)` both clamped cleanly at `x = 48`, leaving both sidebar icons uncovered; clicking `−` at `(1166, 72)` minimized `Home` directly into the sidebar, and clicking `Home` in the sidebar reopened it. Captures saved in gitignored `build/screenshots/icon-clearance-minimize/`.

**Needs human check** — Confirm minimize animation feel (including with an unsaved file and in splits) and icon clearance with macOS Sidebar Icon Size set to Small/Large.

**Note** — Committed on `main`.

**Next** — Continue Step 2e in Current state.

## Title bar alignment when opening a folder

**Request** — Commit the sidebar icon clearance and view minimize changes, then fix the misaligned title bar shown when opening a folder (where the folder title sat beside the traffic lights above the sidebar while the sidebar toggle and a stray separator were pushed right of the divider).

**Changed**
- `Sources/Pre/WorkspaceWindow.swift` — Removed `ProxyIcon` (`.navigationDocument(url)` applied conditionally on `NavigationSplitView`), which caused macOS 27 with `.windowToolbarStyle(.unifiedCompact)` to place the document title above the sidebar and push the sidebar toggle and tracking separator into the detail area. Set `window?.representedURL = mainFolder` directly in `WorkspaceWindowModel.window.didSet` and `WorkspaceWindowModel.open(main:)`.
- `.agents/skills/native-editor/SKILL.md` — Recorded the `.navigationDocument(url)` vs `NSWindow.representedURL` finding under Toolchain and layout findings.

**Verification** — `swift build`, `scripts/test.sh` (95 tests in 13 suites passed), `scripts/build-app.sh`, and `git diff --check`. In the signed `build/Pre.app`: opened `/tmp/prefolders/Alpha` from the Home window (`build/screenshots/titlebar-bug/03-alpha-fixed.png`), collapsed (`04-alpha-collapsed.png`) and re-expanded (`05-alpha-reexpanded.png`) the sidebar with `⌃⌘S`, and opened `/tmp/prefolders/Beta` in a second window (`06-beta-window.png`). Confirmed `[traffic lights] ...... [◫]` align cleanly over the sidebar, `Alpha`/`Beta` sit cleanly to the right of the divider with no stray separator, `[◫]` sits beside the traffic lights when collapsed, and `AXDocument` reports `file:///tmp/prefolders/Alpha/` and `file:///tmp/prefolders/Beta/` on their respective windows.

**Needs human check** — Confirm Command-clicking the window title (`Alpha` / `Beta`) shows the native folder path popup menu and proxy icon on hover.

**Note** — Committed on `main`. Temporary verification captures under `build/screenshots/titlebar-bug/` are gitignored.

**Next** — Continue Step 2e in Current state (or commit the title-bar alignment fix first if ready).

## Continuous main-area background behind the title bar

**Request** — Keep the title bar visible and make its background match the rest of the main window canvas without a two-tone seam.

**Changed**
- `Sources/Pre/WorkspaceWindow.swift` — Changed the detail column to `Color.clear` with `.background(Color(nsColor: .underPageBackgroundColor).ignoresSafeArea(edges: .top))` so `.underPageBackgroundColor` extends seamlessly behind the transparent main-area title bar while `.onGeometryChange` still measures `mainAreaFrame` below the title bar.
- `Sources/Pre/SmartEntrySidebar.swift` — Added `.safeAreaPadding(.top, 6)` on the sidebar `List` (`.contentMargins(.top, ...)` is ignored by `.listStyle(.sidebar)` on macOS 27), moving the first sidebar entry pill from `y = 40.0 pt` to `y = 46.0 pt` so it has comfortable breathing room below the traffic lights and sidebar toggle while still scrolling seamlessly under the title bar.
- `Sources/Pre/MainAreaTree.swift` — Reduced `innerArea`'s top inset from `10 pt` to `6 pt` (keeping `10 pt` on left, right, and bottom), moving the top view card from `y = 50.0 pt` up to `y = 46.0 pt` so the view card and first sidebar entry align horizontally across the divider.

**Verification** — `swift build`, `scripts/test.sh` (95 tests in 13 suites passed), `scripts/build-app.sh`, and `git diff --check`. In the signed `build/Pre.app`: verified pixel-exact `rgb(40, 40, 40)` continuity across the main title bar and gutter in expanded and collapsed states (`build/screenshots/clear-titlebar/`), and verified exact `y = 46.0 pt` pixel-row alignment for both the first sidebar entry pill and top view card across Home, `Alpha`, and `overflow` (including top and scrolled states with the group separator line, `build/screenshots/top-spacing/`).

**Needs human check** — Confirm appearance in light mode as well as dark mode.

**Note** — Committed on `main`. Temporary captures under `build/screenshots/clear-titlebar/` and `build/screenshots/top-spacing/` are gitignored.

**Next** — Continue Step 2e in Current state (or commit the seamless title-bar background change first if ready).

## Draggable popup title bar

**Request** — Commit the title-bar background and top-spacing alignment (`e39f53e`), then make a popup's title bar draggable like a view's title bar.

**Changed**
- `Sources/Pre/SmartEntrySidebar.swift` — Added `endDrag: () -> Void = {}` to `EntryDragPointer` and implemented `NSDraggingSource.draggingSession(_:endedAt:operation:)` on `PointerView` to notify when a drag session ends.
- `Sources/Pre/SwipeController.swift` — Added `Popup.isDragging` (excluded from `isPresented`), `beginPopupDrag()` (fades the popup and dimming scrim out while keeping the `NSDraggingSource` mounted), and `endPopupDrag()` (restores the popup on the next run-loop turn if the drag was cancelled or dropped outside this window's main area).
- `Sources/Pre/PopupLayer.swift` — Added `beginDrag` / `endDrag` callbacks to `EntryCard` and enabled `EntryDragPointer` on popup headers as well as view headers.
- `Sources/Pre/MainAreaTree.swift` — While a popup is being dragged, hides the scrim and popup card and lowers their `zIndex` (`-2` / `-1`) while enabling background hit-testing so AppKit drag-destination hit-testing reaches every view and empty-area drop zone underneath (including directly inside the popup's old rectangle). Passed `SwipeController` into `ViewDropDelegate` and read `draggedEntry` synchronously from `NSPasteboard(name: .drag)` in `performDrop` so `model.drop` and `controller.clearPopup()` finish before `draggingSession(_:endedAt:operation:)` fires.
- `.agents/skills/native-editor/SKILL.md` — Recorded the AppKit drag-destination `zIndex` vs `.allowsHitTesting(false)` finding and synchronous `performDrop` popup cleanup under Splits and drag and drop.

**Verification** — `swift build`, `scripts/test.sh` (95 tests in 13 suites passed), `scripts/build-app.sh`, and `git diff --check`. In the signed `build/Pre.app` (`-PreSidebarFixture minimal`, captures in gitignored `build/screenshots/popup-drag/`):
- Dragging the `Changes` popup title to the sidebar cancels cleanly and restores the popup (`02-after-cancel-drag.png`).
- Dragging the `Changes` popup title to the right edge (`03-after-drop-split.png`) and bottom edge (`04-mid-drag-highlight.png`, `05-after-bottom-split.png`) of `Home` highlights the target zone, splits `Home` and `Changes`, and clears the popup.
- Dragging the `Changes` popup title to the center of `Home` directly inside the popup's old rectangle (`12-center-mid-drag.png`, `13-center-after-drop.png`) highlights the replace zone and replaces `Home` with `Changes`.
- Left-swiping the sole `Home` view into a popup and dragging its title into the empty main area directly inside the popup's old rectangle (`10-sole-mid-drag.png`, `11-sole-after-drop.png`) highlights the empty main area and docks `Home` back as a view.

**Needs human check** — Confirm physical trackpad/mouse feel when dragging a popup title bar across splits, onto an empty main area, cancelling, and dragging a popup with unsaved file edits to confirm the live buffer/editor state carries seamlessly into the docked view.

**Note** — Previous title-bar work was committed on `main` as `e39f53e` (`Match main title bar background and align top spacing`). Popup-title dragging is uncommitted on `main` above `e39f53e`.

**Next** — Continue Step 2e in Current state (or commit the draggable popup title bar change first if ready).

## Drop highlight follows the view's corner radius

**Request** — When dragging onto an existing view, the light-blue highlight should have the same corner radius as the view.

**Changed** — `Sources/Pre/MainAreaTree.swift`: `ViewLeaf.dropHighlight` now draws and strokes an `UnevenRoundedRectangle` with `PopupMetrics.cornerRadius` on the corners the highlight shares with the view (all four for replace, the outer two for a split half), instead of a square rectangle clipped to the card, which cut the 2 pt stroke off at the corners.

**Verification** — `swift build`, `scripts/build-app.sh`, opened `/tmp/prefolders/Alpha` with Lexer.swift open, then `swift scripts/pointer.swift drag 77 139 290 460 --no-up` (README row onto the view's left half) and `... drag 290 460 660 460 --no-up` (center), captured with `scripts/capture-window.sh`: the left-half highlight is rounded at the top-left and bottom-left and square at the split line; the replace highlight is rounded on all four corners and matches the card.

**Note** — `scripts/pointer.swift` coordinates are relative to Pre's window, in points.

**Next** — Unchanged: step 2e (see Current state).


## Unified input box moves to the main area's title bar

**Milestone** — Layout change outside the numbered steps (prepares step 5's popover sheet).

**Request** — Move the sidebar's search box to the main area's title bar, which is wider; then "make the step".

**Changed**
- `Sources/Pre/WorkspaceWindow.swift` — The detail column adds a `.principal` toolbar item holding `UnifiedInputBox`, sized to half the main area's width (160–520 pt) from the new `WorkspaceWindowModel.mainAreaWidth`. New `inputFocusRequest` counter.
- `Sources/Pre/UnifiedInputBox.swift` — Now wraps an `NSTextField` (`InputTextField`) so ⌘K can make it first responder; tinted focus ring follows `becomeFirstResponder`/end editing; Esc clears the text and returns focus to the last other responder, tracked by KVO on `NSWindow.firstResponder`.
- `Sources/Pre/WorkspaceCommands.swift` — Go › Search, Create, Run… (⌘K).
- `Sources/Pre/SmartEntrySidebar.swift` — Removed the bottom `safeAreaBar` and its hard scroll edge; rows now run to the window's bottom.
- `DESIGN.md` (window layout, sketch, §1, §5, open questions), `PLAN.md` (native checklist, step 5) and `.agents/skills/native-editor/SKILL.md` (toolbar sizing, toolbar focus, System Events path) updated.

**Verification** — `swift build`, `scripts/test.sh` (95 tests in 13 suites passed), `scripts/build-app.sh`. In the signed `build/Pre.app` (captures in gitignored `build/screenshots/input-*.png`):
- `-PreSidebarFixture overflow`: the box is centered over the main area beside the title; after `swift scripts/scroll-sidebar.swift -300` the last row sits at the window's bottom with no box under it.
- ⌘K after clicking a sidebar row, then typing `xyz`: System Events reads the field as `xyz, focused true`; focus ring drawn. Esc → empty, not focused. Same from the file explorer list.
- Opened this repo, PLAN.md in the editor, clicked line 1's end, ⌘K, typed `plan` (`plan, true`), Esc (`"", false`), typed `Z`: it landed at the end of line 1, so focus and caret returned to the editor. Undone with ⌘Z; `git status` showed PLAN.md unchanged.
- Sidebar collapsed (⌃⌘S): the box stays centered in the title bar. Window 760 pt wide: field 232 pt, nothing in the toolbar overflow menu; 1200 pt wide: 452 pt.

**Needs human check** — Whether the title-bar placement and width feel right at your usual window sizes and in full screen; clicking into the box with a real mouse; light mode appearance.

**Note** — After collapsing the sidebar from the keyboard, focus moved into the box on its own (AppKit picks the next key view once the list is gone). No longer happens since the box left the toolbar (see "Input box leaves the toolbar"). `@FocusState` couldn't focus the toolbar field from the sidebar or the editor; don't switch back to a SwiftUI `TextField` without checking that.

**Next** — Unchanged: step 2e (see Current state).

## Idle input box shows the window title

**Request** — Commit the input box move (`5e649b3`), then replace the "Search, create, run" text with the window title, as VS Code does.

**Changed**
- `Sources/Pre/UnifiedInputBox.swift` — Takes `title`. While empty and unfocused it shows the magnifier and title centered; focused, the left magnifier and the "Search, create, run" placeholder. The placeholder is suppressed by `PlaceholderCell` (an `NSTextFieldCell` that skips drawing while idle). Accessibility value is the title while empty.
- `Sources/Pre/WorkspaceWindow.swift` — Passes the folder name (or "Pre"); `.toolbar(removing: .title)` hides the left title. `.navigationTitle` stays for the Window menu.
- `DESIGN.md`, `PLAN.md`, `.agents/skills/native-editor/SKILL.md` updated.

**Verification** — `swift build`, `scripts/test.sh` (95 tests passed), `scripts/build-app.sh`. With this repo open and PLAN.md in the editor (captures `build/screenshots/title-*.png`): idle shows "⌕ pre" centered with no title on the left; ⌘K after clicking the editor shows the focus ring and placeholder (System Events: `"", true`); typing `lex` → `lex, true`; Esc → `"", false` and back to "⌕ pre", caret back in the editor; clicking the idle box → `"", true`. With the sidebar collapsed the box stays centered. System Events still reports the window's name as `pre`.

**Needs human check** — Whether the centered idle title reads well; real-mouse clicks on the box.

**Note** — Hiding the title also hides the proxy icon and its ⌘-click path menu (PLAN's checklist listed "title with proxy icon"; replaced with the Window menu title). `representedURL` is still set. If the proxy icon matters, a later step could add it to the box. First attempts failed: an empty placeholder while idle made ⌘K lose focus immediately, and `.opacity(0)` hid the field from accessibility.

**Next** — Unchanged: step 2e (see Current state).

## Input box icon and click-away

**Request** — A better icon than the magnifier, which covers only part of the box's job; clicking blank title bar should unfocus the box.

**Changed** — `Sources/Pre/UnifiedInputBox.swift`: the icon is SF Symbol `command` (⌘: runs, creates and takes intent as well as searching, and hints at ⌘K), in a fixed 16 pt slot; layout constants (`iconWidth`, `horizontalPadding`, `spacing`, `height`) are shared with the hit rect. `FocusReportingTextField` installs a local mouse-down monitor: a click outside the box while editing restores the previous responder on the next turn unless the click already moved focus, keeping the text. Esc and click-away share `returnFocus()`. `DESIGN.md` and the native-editor skill updated.

**Verification** — `swift build`, `scripts/test.sh` (95 passed), `scripts/build-app.sh`; this repo open with PLAN.md in the editor (captures `build/screenshots/icon-*.png`). Idle shows "⌘ pre" centered. ⌘K + `abc` → `abc, true`. Click on the box's ⌘ icon (472, 20) → still `abc, true`. Click blank title bar (1100, 20) → `abc, false`, box shows "⌘ abc" without the ring; typing `Z` then landed at the editor's caret (undone with ⌘Z; `git diff PLAN.md` has no `editorZ`). Click into the box → `abc, true`; click the sidebar's title area (120, 20) → `abc, false`.

**Needs human check** — Dragging the window by the title bar while the box is focused (synthetic drags don't move windows); whether ⌘ reads well as the box's icon.

**Note** — Click-away keeps typed text on purpose (a stray click shouldn't lose a half-written intent); Esc clears. Step 5's popover sheet should close on the same click-away.

**Next** — Unchanged: step 2e (see Current state).

## Input box without an icon

**Request** — A ⌘ always shown in the title bar felt weird.

**Changed** — `Sources/Pre/UnifiedInputBox.swift`: no icon at all. Idle: the title alone, centered and secondary; focused: the "Search, create, run" placeholder at the leading edge. The click-away hit rect is now the field plus 10 pt padding. `DESIGN.md` updated.

**Verification** — `scripts/test.sh` (95 passed), `scripts/build-app.sh`; captures `build/screenshots/noicon-*.png`: idle shows "pre" centered; ⌘K shows the ring and placeholder; `abc` → `abc, true`; a click in the box's left padding keeps focus; a click on blank title bar → `abc, false`; Esc → `"", false`.

**Needs human check** — Whether the box still reads as clickable without an icon.

**Next** — Unchanged: step 2e (see Current state).

## Whole title bar drags the window

**Request** — Commit the idle-title box (`5105803`); the draggable area of the title bar seemed inconsistent.

**Finding** — Logging `hitTest` from the theme frame for clicks across the title bar: only points on toolbar items (the sidebar toggle's slot, the input box's slot above and below the box) hit AppKit's `NSToolbarItemViewer`. Everywhere else (most of the sidebar's and main area's title bar) hit the columns' SwiftUI `NSHostingView`s, which extend under the transparent title bar and don't reliably start a window drag.

**Changed** — New `Sources/Pre/TitlebarDragArea.swift`: an `NSView` strip the title bar's height (`safeAreaInsets.top`) whose `mouseDown` calls `window.performDrag(with:)`, and on double-click zooms, minimizes or does nothing per `AppleActionOnDoubleClick`. `WorkspaceWindow` puts it in the existing top overlay (`ZStack` with `MainAreaTree`; another modifier pushed the body past the type checker's limit). Skill updated.

**Verification** — `swift build`, `scripts/test.sh` (95 passed), `scripts/build-app.sh`. With a temporary hit-test logger (removed), clicks at 13 title-bar points: every blank point now hits `StripView`; toolbar items still hit `NSToolbarItemViewer`, the box hits its field, and a point 2 pt below the title bar hits the main area. The sidebar toggle still collapses and expands, the box still takes focus on click, and click-away still unfocuses it.

**Needs human check** — Dragging the window from all along the title bar (sidebar side, around the box, right end, with the sidebar collapsed, with a popup open); double-clicking blank title bar zooms. Synthetic drags don't move windows here.

**Next** — Unchanged: step 2e (see Current state).

## Input box leaves the toolbar

**Request** — After the drag strip, part of the input box was no longer clickable.

**Finding** — The hit-test logger (temporary, removed) showed most of the box hitting the strip; System Events showed the toolbar item group at 160 × 40 pt while the box drew 512 pt. A SwiftUI toolbar item keeps the size AppKit gave it at creation (160 pt, before the main area's width was known), so only its middle 160 pt ever took clicks; before the strip, the rest fell through to the content and didn't focus the box either.

**Changed** — `Sources/Pre/TitlebarDragArea.swift` now holds `TitlebarContent`: the drag strip plus the unified input box, drawn in the window's top overlay, centered on `SwipeController.mainAreaFrame` (half its width, 160–520 pt) and vertically in the title bar. The `.principal` toolbar item and `WorkspaceWindowModel.mainAreaWidth` are gone. Skill updated (toolbar sizing, new System Events path `text field 1 of group 1 of group 1 of window 1`).

**Verification** — `swift build`, `scripts/test.sh` (95 passed), `scripts/build-app.sh`. Hit-test log over a 3 × 3 grid across the box (both ends, top and bottom edges): every point hits the field or the box's SwiftUI view; blank title bar still hits the strip. Clicking each corner of the box from the editor → `"", true`; ⌘K → `"", true`; click-away → `abc, false`. Captures `build/screenshots/band-*.png`: idle and focused look as before; centered over the main area with the sidebar collapsed and in a 760 pt window. Collapsing the sidebar no longer moves focus into the box.

**Needs human check** — Clicking all over the box with a real mouse; dragging the window from blank title bar; the box following the sidebar collapse animation smoothly.

**Next** — Unchanged: step 2e (see Current state).

## Cursor follows the popup, not the view behind it

**Request** — Commit the title bar changes together (`dac41e9`); with a popup open, the cursor followed the content behind it rather than the popup.

**Finding** — `EditorTextView` claimed its visible rect with an I-beam cursor rect, and the window applies cursor rects regardless of the SwiftUI popup and backdrop drawn above.

**Changed** — `Sources/Pre/FileBuffer.swift` (`EditorTextView`): no cursor rect; a tracking area for cursor updates and mouse moves sets the I-beam only where the window's hit test reaches this text view, does nothing over another text view (an editor in the popup, the input box), and sets the arrow elsewhere. The I-beam is re-set on the next run-loop turn because views underneath (the sidebar's scroller) can set the arrow after it for the same move. Skill updated, including how to read the cursor from a script.

**Verification** — `swift build`, `scripts/test.sh` (95 passed), `scripts/build-app.sh`. With this repo open and Info.plist in a view, cursor read with `NSCursor.currentSystem?.hotSpot` after `scripts/pointer.swift move`: explorer popup over the editor → arrow over the popup (over the editor and over the sidebar edge) and its backdrop; after closing it, the editor → I-beam. AGENTS.md as a popup over the editor: its text → I-beam all along a sweep from x 300 to 90 across the sidebar's edge (before the re-set, x 200 gave the arrow), its header and the backdrop → arrow. Sidebar → arrow.

**Needs human check** — Moving a real mouse or trackpad over popups (file and explorer) and their backdrop, especially near the sidebar's right edge, without flicker.

**Next** — Unchanged: step 2e (see Current state).

## Keyboard focus in views, ahead of Just type

**Request** — Commit the Just type design (`7047f8e`), then prepare for Just type: Esc in a view should only drop the keyboard focus, and a focused view should show its ring even when it is the only view.

**Changed** — `WorkspaceWindowModel.keyResponderFrame` (KVO on `NSWindow.firstResponder`; the field editor counts as its text field; nil when the window itself has it) drives the ring in `ViewLeaf.hasKeyFocus`: focused view and the responder's visible rect centered inside the card, no longer `leaves.count > 1`. `FocusOnClick` now returns whether it focused (false under a popup), and after a focusing click makes its own `MonitorView` first responder when nothing inside the card took the keys (Home, blank space); `MonitorView.cancelOperation` gives the keys to the window. `EditorTextView.cancelOperation` does the same unless text is marked (NSTextView's default Esc opens completions). The explorer uses `.onExitCommand`. Native-editor skill updated.

**Verification** — `swift build`, `scripts/test.sh` (95 passed), `scripts/build-app.sh`; `/tmp/prejt` with `a.txt`, one view at a time, captures `build/screenshots/jt-*.png`. Explorer: click a row → ring on the single view; Esc → ring gone, row selection turns inactive gray. Editor (a.txt): click text → ring; Esc → ring gone, no completion list; typing `zz` then leaves the file unchanged. Clicking a sidebar row → row active, no ring.

**Fix: ring behind a popup** — The human saw clicking a popup light the view behind it. `focusView` was never called (`FocusOnClick` already ignores clicks under a popup); the ring check placed the popup's key view inside the focused view's frame. `ViewLeaf.hasKeyFocus` now returns false while a popup is up and not dismissing. Verified: a.txt focused with the ring, explorer popup opened over it by `swift scripts/swipe.swift 80 61 120 0 12`, clicking its row and its blank space (`jt-10.png`, `jt-11.png`) → no ring behind. The bug itself was not reproduced before the fix (the first attempt went to the human's own Pre window).

**Needs human check** — The ring with two or more views and in Home; Esc during Pinyin or dead-key composition in the editor (should cancel the composition, not drop focus); a file popup's editor over a focused view (no ring behind, ring back on the view after the popup closes and the view is clicked).

**Note** — Esc no longer clears the explorer selection or anything else in a view; the popup is not dismissed by Esc (unchanged).

**Next** — Unchanged: step 2e (see Current state).

## Esc in the sidebar

**Request** — Commit the view focus work (`0bf26fd`, after the human confirmed quitting and reopening works), then decide Esc in the sidebar. Agreed: the same rule as views (let go of the keys), with an open popup closed first.

**Changed** — `SmartEntrySidebar`: `.onExitCommand` dismisses the popup through `SwipeController.dismissPopup()` when one is up and not dismissing, otherwise `makeFirstResponder(nil)`. Skill updated.

**Verification** — `swift build`, `scripts/build-app.sh`. Home window with the sidebar focused: Esc → Home row turns inactive gray (`build/screenshots/sb-1.png`). `/tmp/prejt`: click the prejt row, swipe the a.txt row right into a popup (`swift scripts/swipe.swift 80 107 120 0 12`, `sb-5.png`), Esc → popup closes and the prejt row stays active (`sb-6.png`), Esc again → row inactive (`sb-7.png`).

**Needs human check** — None beyond the earlier entries; Esc inside a popup was decided next.

**Next** — Unchanged: step 2e (see Current state).

## Esc inside a popup closes it

**Request** — Commit the sidebar Esc (`083f3a7`), then apply the agreed popup behavior: Esc in a popup's content closes the popup.

**Changed** — One rule in `WorkspaceWindowModel.escape()`: close the popup if one is up (`dismissPopupForEscape`, set by the window to `SwipeController.dismissPopup()`), else `makeFirstResponder(nil)`. Every Esc site calls it: the sidebar and explorer (`.onExitCommand`), `FocusOnClick.MonitorView.cancelOperation` (Home, blank space), and `EditorTextView.cancelOperation` through the new `FileBuffer.escape` (still passing to super while text is marked). Skill updated.

**Verification** — `swift build`, `scripts/test.sh` (95 passed), `scripts/build-app.sh`; `/tmp/prejt`. Explorer popup over the a.txt view (swipe the prejt row), click its a.txt row, Esc → popup closes (`build/screenshots/pp-3.png`, `pp-4.png`). Minimize the a.txt view, swipe its row into an editor popup, click the text (caret shows), Esc → popup closes, main area shows No View Open (`pp-5.png`, `pp-6.png`).

**Needs human check** — Esc during Pinyin or dead-key composition inside a popup editor (should cancel the composition, not close the popup).

**Next** — Unchanged: step 2e (see Current state).

## Filled icon on sidebar entries shown in a view

**Request** — Add a visual hint on sidebar entries whose view is already open, so users can predict that a right swipe won't open a popup. The human rejected the first try, a dot at the row's leading edge, because it didn't go well with the selection highlight, and asked for a decoration on the icon instead.

**Changed** — `SidebarEntryRow` (`Sources/Pre/SmartEntrySidebar.swift`) passes `isInView` (`window.area.layout.view(containing:) != nil`, the same rule as the swipe's `CardSwipeTarget.sidebar(hasPane:)`) to `SmartEntryRow`. `SmartEntryRow` then draws its icon with `.symbolVariant(.fill)` and swaps it with a `.symbolEffect(.replace)` transition. The popup label keeps the outline. The row's accessibility value reads "open in a view". Symbols without a `.fill` variant were changed: Changes `plusminus` → `plusminus.circle`, Diff `doc.text.magnifyingglass` → `rectangle.split.2x1` (also used in the Go menu and pane headers). `clock.arrow.circlepath` (recently closed) has no fill, but those entries are never in a view.

**Verification** — `swift build`, `scripts/test.sh` (95 passed), `scripts/build-app.sh`; `/tmp/prefolders/Alpha` restored with Package.swift | README.md. README and Package.swift showed filled icons, Lexer.swift and Alpha outlines. This held on the accent selection (`build/screenshots/open-fill.png`) and, after clicking into the editor, on the gray selection (`open-fill-2.png`). The earlier dot try is in `open-dot*.png`.

**Needs human check** — Whether the fill reads clearly enough at a glance and in light mode; whether the new Diff icon is acceptable.

**Next** — Unchanged: step 2e (see Current state).


## Blank clicks clear keyboard focus · 2026-11-22

**Human request** — Clicking blank space in the sidebar, main area, or title bar should clear current focus like Escape.

**Changes** — Sidebar blank clicks use the native outline's row hit test in `SmartEntrySidebar.swift`. The main canvas and Home/empty states handle background taps in `MainAreaTree.swift` and `MainArea.swift`. The drag strip hands focus back before handling window drag or double-click in `TitlebarDragArea.swift`. All use `WorkspaceWindowModel.escape()`.

**Verification** — `swift build`, `scripts/test.sh` (95 passed) and `scripts/build-app.sh` succeeded. With the signed bundle launched using `-PreSidebarFixture minimal`, `swift scripts/pointer.swift click 70 65` focused the sidebar outline. Blank clicks at `70 400`, `500 400`, `220 400`, `1000 20`, and `130 20` each returned `AXFocusedUIElement` to the window. Clicking the middle of the title bar still focused the input field, and a blank sidebar click ended editing with the typed text preserved. `swift scripts/swipe.swift 70 94 140 0 12` opened Changes as a popup and a blank title-bar click dismissed it, confirmed in before/after captures. In workspace mode with `/tmp/prefolders/Alpha` open, clicking the Package.swift editor focused its text area. Blank sidebar, canvas margin and title-bar clicks each returned focus to the window. Clicking the Package.swift sidebar row restored outline focus.

**Needs human check** — Drag the window by the title bar with a physical pointer after focusing an editor. Synthetic drags on this Mac do not move windows.

**Note** — The native outline can retake focus after a deferred reset. The sidebar consumes only plain or modified left presses that hit empty list space, excluding Control-clicks and scrollbar presses. The native-editor skill records the finding.

**Next** — Resume step 2e from Current state. A clean Lexer.swift sidebar swipe should close its pane and remove its row, then ⌘Z should restore both in place. The same swipe on a dirty file should prompt first.

## No fill transition for sidebar icons · 2026-11-22

**Human request** — Make the transition between filled and unfilled sidebar icons faster; a 2.5× faster replace was still distracting, so try it with no animation.

**Changes** — The icon in `SmartEntrySidebar.swift` uses `.contentTransition(.identity)` instead of `.symbolEffect(.replace)`, so the fill swaps instantly. The `.speed(2.5)` replace was tried first.

**Verification** — `swift build` and `scripts/build-app.sh` succeeded.

**Needs human check** — Open and close an entry in a view and judge whether the instant swap reads better than an animated one.

**Next** — Resume step 2e from Current state. A clean Lexer.swift sidebar swipe should close its pane and remove its row, then ⌘Z should restore both in place. The same swipe on a dirty file should prompt first.

## Step 2e · Swipe-left close and undo · 2026-11-22

**Human request** — Proceed with the implementation of step 2e (swipe-left close and undo, completing step 2).

**Changes**
- `Sources/EditorCore/SidebarClose.swift` (new) — `SidebarClose` state and undo record (`close`, `undo`, `releaseSlot`, `endSwipeUndo`, `unhide`). Separates `holdsSlot` (held empty row slot until pointer moves > 8 pt) from `canSwipeUndo` (stays active for blank-sidebar right-swipe undo until a click, non-⌘Z key, another gesture, or view change).
- `Sources/EditorCore/MainAreaState.swift`, `Sources/EditorCore/MainAreaLayout.swift`, `Sources/EditorCore/SidebarList.swift`, `Sources/EditorCore/SwipeTracker.swift`, `Sources/EditorCore/WindowFolders.swift` — Added `MainAreaState.remove(_:)` and `MainAreaState.restore(_:before:after:)` (exact layout restoration when unchanged, matching `expandPopup`, and location-memory fallback otherwise), persisted `hidden` persistent entry IDs in `.pre/main-area.json` (pruning deleted `file:`/`folder:` IDs on load), `SidebarList` filtering of hidden entries and insertion of the held empty slot (`slotID`), `CardSwipeTarget.undoClose` (blank sidebar / empty slot right-swipe undo), `RecentFiles.insert(_:at:)`, and `WindowFolders.insertReference(_:at:)`.
- `Sources/Pre/SidebarCloseUI.swift` (new), `Sources/Pre/SwipeController.swift`, `Sources/Pre/SmartEntrySidebar.swift`, `Sources/Pre/WorkspaceCommands.swift`, `Sources/Pre/WorkspaceWindow.swift` — Wired committed left swipes and context-menu `Close` / `Hide` / `Remove Reference` actions through `WorkspaceWindowModel.closeFromSidebar(_:bySwipe:)`, reusing `UnsavedChangesUI` (`ask(about:scope:)`) for dirty files. Left-swipe commit triggers `.levelChange` haptic feedback and slides the row out while holding its empty slot (`isSlot` excluded from `SwipeController.rowFrames` and `EntryDragPointer.PointerView.hitTest(_:)` so an unmoved right swipe hits `.undoClose`). `UndoCommands` routes `⌘Z` to `undoSidebarClose()` (with dynamic `Undo Close / Hide / Remove <title>` menu text) while swipe undo is open or when no `NSTextView` has keyboard focus, and leaves `⌘Z` to the focused editor while typing. Fixed separator-line visibility when hiding all persistent entries or closing boundary rows (`EdgeMetric(y:isEdge:)`), kept `Go` menu persistent entries synced (keeping hidden persistent entries, dropping removed reference folders immediately), and passed explicit `isSelected` into `SidebarEntryRow` / `SmartEntryRow` with selection synced inside `withAnimation(Motion.layout)` so unfocused `⌘Z` undo updates row font weight cleanly.
- `Tests/EditorCoreTests/SidebarCloseTests.swift` (new) — 18 unit tests covering clean close, exact & fallback undo, persistent hide/unhide, held slot vs blank-sidebar `canSwipeUndo`, menu close without slot, fixture non-persistent close/undo, popup close/undo, `MainAreaStore` `hidden` round-trip/pruning, `RecentFiles`/`WindowFolders` indexed restore, and `CardSwipeTarget.undoClose`.
- `.agents/skills/native-editor/SKILL.md` — Recorded durable findings on `EntryDragPointer.isSlot` hit-testing, `holdsSlot` vs `canSwipeUndo`, unfocused `List` cell selection weight updates, and `SeparatorLineOverlay` boundary tracking.

**Verification**
- `swift build` — passed.
- `scripts/test.sh` — **113 tests in 14 suites passed** (0.038s).
- `scripts/build-app.sh` — built and signed `build/Pre.app` with `"Pre Local Signing"`.
- `git diff --check` — clean.
- Verified in the signed `build/Pre.app` with `/tmp/prefolders/Alpha` showing `Tokens.swift | Lexer.swift` (captures in `build/screenshots/step-2e/` and `build/screenshots/step-2e-v2/`):
  - Clean left swipe on `Lexer.swift` (`swift scripts/swipe.swift 76 107 -120 0 12`): closed its pane (`Tokens.swift` filled main area), slid `Lexer.swift` out while holding its empty slot, Edit menu showed `"Undo Close Lexer.swift"`.
  - Unmoved right swipe (`swift scripts/swipe.swift 76 107 120 0 12`): restored `Lexer.swift` row and `Tokens.swift | Lexer.swift` split.
  - Left swipe then `swift scripts/pointer.swift move 76 400`: collapsed empty slot; right swipe on blank sidebar (`swift scripts/swipe.swift 76 400 120 0 12`) still restored `Lexer.swift` and split.
  - Left swipe then blank sidebar click (`swift scripts/pointer.swift click 76 400`): ended right-swipe undo (subsequent blank right swipe was a no-op); pressing `⌘Z` while sidebar was unfocused restored `Lexer.swift` and split with `Lexer.swift` bold and `Tokens.swift` regular.
  - Dirty `Lexer.swift` while its `NSTextView` had keyboard focus: first `swift scripts/swipe.swift 76 107 -120 0 12` opened the native macOS Save / Don't Save / Cancel sheet; `Cancel` kept `Lexer.swift` open and dirty; second swipe → `Save` wrote the edit to disk, closed `Lexer.swift`, removed its row, and cleared the edited dot; `Don't Save` reverted and closed.
  - Editor undo priority: with a pending sidebar close, typing in `Tokens.swift` showed `Edit › Undo` and `⌘Z` undid the typed text without restoring `Lexer.swift`; pressing Escape switched `Edit › Undo Close Lexer.swift` and `⌘Z` restored `Lexer.swift`.
  - Persistent hide & restore: right-click `Alpha` → `Hide` hid `Alpha` with no stray separator line above `Tokens.swift`, kept `Alpha` in the `Go` menu, showed `Edit › Undo Hide Alpha`; `⌘1` restored `Alpha` to the sidebar and opened its explorer.
  - Reference folder removal & undo: added `/tmp/prefolders/Beta` via `File › Add Reference Folder…`; left swipe on `Beta` (`swift scripts/swipe.swift 76 94 -120 0 12`) closed its pane, held its empty slot, showed `Edit › Undo Remove Beta`, removed `Beta` from the `Go` menu immediately, cleared `.pre/references.json`, and left `/tmp/prefolders/Beta` untouched on disk; unmoved right swipe (`swift scripts/swipe.swift 76 94 120 0 12`) restored `Beta` in place, its split pane, the `Go` menu entry, and `.pre/references.json`.
  - Context-menu `Close` on `Tokens.swift` removed it without holding a slot, and `⌘Z` restored it.

**Needs human check**
- Physical trackpad feel of the left swipe (row tracking, `xmark` reveal, commit threshold, `.levelChange` haptic tick on crossing close commit, slide-out, and held empty slot collapsing as the pointer moves away).
- Physical trackpad feel of right-swipe undo (both with pointer unmoved over the held slot and after moving to blank sidebar area).
- Visual appearance of the swipe-close `xmark` hint, held slot, and separator line transitions in Light Mode.

**Note** — `MainAreaStore.File` keeps `version = 1` with an optional `hidden: [String]?` field (omitted when empty, backwards compatible with existing `.pre/main-area.json` files). Reference folder removal stores its prior index on `WorkspaceWindowModel.removedReference` so undo puts it back in its original position.

**Next** — Step 3: Disk sync (see Current state).

## Step 2e follow-up · Moving swipe highlight and halfway confirmation hold · 2026-11-22

**Human request** — Commit Step 2e first, then make the sidebar selection highlight background move with the left swipe, and make entries needing confirmation stay halfway (opening the confirm dialog when swiped halfway and preventing further movement before confirmation).

**Changes**
- Committed Step 2e on `step-2e-swipe-close` as `1c73aaa` (`"Step 2e: Swipe-left close and undo"`).
- `Sources/EditorCore/SwipeTracker.swift`, `Tests/EditorCoreTests/SwipeTrackerTests.swift` — Added `SwipeTracker.confirmHoldDistance(forRowWidth:configuration:)` (half row width clamped to `[commitDistance, resistanceStart]`), `leftDisplayOffset(holdingAt:)`, and `isPastConfirmHold(distance:)`, with 2 new Swift Testing tests.
- `Sources/Pre/SidebarCloseUI.swift` — Added `needsCloseConfirmation(_:)` and an `onDecision: ((Bool) -> Void)?` callback on `closeFromSidebar(_:bySwipe:onDecision:)` reporting whether the entry closed or was cancelled.
- `Sources/Pre/SwipeController.swift` — Added `leftSwipingID` and `confirmingID`, `isSidebarResponder(_:)`, and `refreshSidebarFocus`. Clamps dirty left swipes at `-holdDistance`, fires `.levelChange` haptic and opens the confirm prompt immediately on crossing halfway (and animates to `-holdDistance` on a quick flick released short of halfway), swallows all scroll/momentum events while `confirmingID != nil`, keeps `leftSwipingID` across the full spring-back (`Motion.duration`) on cancel, and clears swipe state on the next run-loop turn after confirmed close so the departing row does not snap right to `x = 0`.
- `Sources/Pre/WorkspaceWindow.swift` — Added `isSidebarFocused` / `refreshKeyResponder()`, hid the stationary native `List` pill in `displayedSelection` while `model.selection == swipe.leftSwipingID` (ignoring `nil` echoes), and blocked selection changes while `confirmingID != nil`.
- `Sources/Pre/SmartEntrySidebar.swift` — Rendered the moving selection pill (`RoundedRectangle(cornerRadius: 8)`, `Color.accentColor` when key & sidebar-focused else `.unemphasizedSelectedContentBackgroundColor`) before `.offset(x: offset)` in `SidebarEntryRow`, passed explicit `selectionIsEmphasized` through `SmartEntryRow` and `SmartEntryBadge` (keeping icons, text, inline details, and unsaved dots crisp white on blue pills), disabled `EntryDragPointer` while confirming, and refreshed sidebar focus in `PointerView.viewDidMoveToWindow()`.
- `.agents/skills/native-editor/SKILL.md` — Recorded the moving selection pill and halfway confirmation lock patterns.

**Verification**
- `swift build` — passed.
- `scripts/test.sh` — **115 tests in 14 suites passed** (0.047s).
- `scripts/build-app.sh` — built and signed `build/Pre.app` with `"Pre Local Signing"`.
- `git diff --check` — clean.
- Verified in signed `build/Pre.app` with `/tmp/prefolders/Alpha` (`build/screenshots/step-2e-polish/`):
  - Focused blue row (`Alpha` and dirty `Lexer.swift` with unsaved dot): mid-swipe `-50 pt` moved the accent-blue pill, white bold label, and white unsaved dot together with no stationary pill left behind, revealing `xmark` on the right; release sprang smoothly back to resting native selection.
  - Unfocused gray row (`Lexer.swift` while editor focused): mid-swipe `-50 pt` moved the gray pill cleanly with the row; clean `-120 pt` close + `+120 pt` right-swipe undo still worked without regression.
  - Dirty `Lexer.swift` swiped `-110 pt` with `--no-end`: stopped halfway (`-92 pt`) and opened the Save / Don't Save / Cancel sheet before fingers lifted (pill dimmed to gray while sheet was key). Sending `end` and another `-120 pt` swipe while the sheet was open did not move the row. Pressing Escape (`Cancel`) sprang `Lexer.swift` back to `x = 0` with blue selection restored; re-swiping and clicking `Don't Save` reverted and closed cleanly.

**Needs human check**
- Physical trackpad feel of the moving selection highlight (including handoff back to the native `List` pill after spring-back) and the halfway stop + haptic tick when swiping a dirty file open into the confirmation sheet, in both Dark and Light Mode.

**Note** — Uncommitted above `1c73aaa` on `step-2e-swipe-close` pending human check / commit request.

**Next** — Step 3: Disk sync (see Current state).

## Step 2e follow-up · Inline Save / Discard swipe actions on edited files · 2026-11-22

**Human request** — Replace the halfway modal confirm sheet on left-swiping edited files with two inline revealed buttons (**Save** and **Discard**), cancelled by swiping right or unfocusing (Esc or clicking elsewhere).

**Changes**
- `Sources/EditorCore/SwipeTracker.swift`, `Tests/EditorCoreTests/SwipeTrackerTests.swift` — Replaced halfway confirm-hold helpers with `leftRevealOffset(revealWidth:)`, `revealedActionOffset(revealWidth:)`, `shouldDismissRevealedActions(revealWidth:)`, and `CardSwipeTarget.revealedClose(String)` routed when swiping over the revealed row or blank sidebar area. Added 3 Swift Testing unit tests.
- `Sources/Pre/SidebarCloseUI.swift` — Added `saveAndCloseFromSidebar(_:)` and `discardAndCloseFromSidebar(_:)`; restored clean `closeFromSidebar(_:bySwipe:)` (retaining the native Save / Don't Save / Cancel sheet for context-menu `Close`, `⌘W`, pane `×`, and window close).
- `Sources/Pre/SwipeController.swift` — Added `SwipeActionMetrics` (`saveWidth = 50`, `discardWidth = 62`, `buttonGap = 4`, `leadingGap = 6`, `revealWidth = 122`), `@Published private(set) var revealedCloseID`, `revealedActionViews`, `openRevealedClose(_:)`, `performSaveRevealedClose(_:)`, `performDiscardRevealedClose(_:)`, `finishRevealedClose(for:)`, `cancelRevealedClose()`, `trackRevealedClose(_:id:)`, and `isRevealedActionHit(at:in:)`. Installed a local event monitor (`[.leftMouseDown, .rightMouseDown, .keyDown]`) and `NSWindow.didResignKeyNotification` observer while revealed so Esc cancels and consumes (without double-unfocusing the editor), clicks inside Save/Discard pass through, clicks on the slid-left portion of the same row cancel and consume (without selecting an unselected row), and clicks elsewhere cancel and pass through.
- `Sources/Pre/WorkspaceWindow.swift` — Wired `model.dismissRevealedClose` (invoked first in `escape()` and on real `firstResponder` changes via `lastFirstResponder`), `swipe.saveAndCloseEntry`, `swipe.discardAndCloseEntry`, selection-change dismissal in `displayedSelection`, and `.onChange(of: model.unsavedEntries)` dismissal when a revealed file is saved via `⌘S`.
- `Sources/Pre/SmartEntrySidebar.swift` — Added `SwipeActionButton` (trailing `32 pt`, `8 pt`-radius pills using an AppKit `HitView` with `.button` accessibility role/title/`accessibilityPerformPress` and press dimming, preventing `NSTableView` selection flash on unselected rows), slid the trailing `Save` + `Discard` overlay alongside the row from just past the `10 pt` sidebar right gutter (`buttonOffset = SwipeActionMetrics.revealWidth + offset + offscreenPad`, with no left mask) so the buttons never overlap the row or get clipped on the left during reveal and spring-back, and separated `EntryDragPointer.isSlot` (closed empty slot excluded from `rowFrames`) from `isInteractionDisabled` (revealed row kept in `rowFrames` for right-swipe and same-row-click cancel) while re-adding `view` to `sidebarRows` in `updateNSView`.
- `scripts/swipe.swift` — Switched from `cghidEventTap` (where WindowServer intermittently drops `scrollWheelEventIsContinuous = 1` events) to `NSEvent.mouseEvent(..., windowNumber: wid)` → `ev.cgEvent` → `.scrollWheel` → `e.postToPid(pid)` for reliable phased swipe delivery.
- `.agents/skills/native-editor/SKILL.md` — Recorded the inline Save/Discard swipe-action pattern, `isSlot` vs `isInteractionDisabled`, Swift 6 non-`Sendable` `NSEvent` monitor pattern, and `scripts/swipe.swift` `postToPid` finding.

**Verification**
- `swift build` — passed.
- `scripts/test.sh` — **116 tests in 14 suites passed** (0.040s).
- `scripts/build-app.sh` — built and signed `build/Pre.app` with `"Pre Local Signing"`.
- `git diff --check` — clean.
- Verified in signed `build/Pre.app` with `/tmp/prefolders/Alpha` (`build/screenshots/step-2e-actions/`):
  - Focused dirty `Lexer.swift` (blue pill + white unsaved dot): `-58 pt` held swipe (`01-mid-reveal.png`) smoothly unmasked red `Discard` behind the sliding blue pill and sprang back on release; `-100 pt` swipe (`02-revealed-blue.png`) latched at `-122 pt` showing slid-left blue pill, `6 pt` gap, blue `Save`, `4 pt` gap, red `Discard` aligned with sidebar pill edges; `+60 pt` right swipe (`03-after-swipe-right-cancel.png`) sprang cleanly back to `x = 0`.
  - Unfocused dirty `Lexer.swift` (editor focused, gray pill): `-100 pt` swipe (`04-revealed-gray.png`) latched with slid-left gray pill + `Save` + `Discard` while editor kept its blue focus ring; `Esc` (`05-after-esc-cancel.png`) cancelled back to `x = 0` without unfocusing the editor; re-reveal + blank sidebar click (`06-after-click-elsewhere-cancel.png`) cancelled cleanly.
  - Clicking **Save** (`07-after-click-save.png`) wrote `// test-edit` to disk and closed `Lexer.swift` cleanly.
  - Unselected dirty `Package.swift` (while `Alpha` selected): `-100 pt` swipe (`08-revealed-unselected.png`) revealed `Save` and `Discard` without flashing blue selection; clicking the slid-left row portion (`08b-click-row-cancel.png`) cancelled back to `x = 0` and kept `Alpha` selected; re-swiping and clicking **Discard** (`09-after-click-discard.png`) reverted `// discard-me` and closed cleanly; reopening, editing, deselecting, immediately swiping left (`10-reopened-unselected-revealed.png`), and clicking **Save** wrote `// saved-cleanly` to disk on the first try.

**Needs human check**
- Physical trackpad feel of sliding a dirty row open to reveal `Save` / `Discard`, resisting past `-122 pt`, swiping right to cancel, and clicking `Save` / `Discard` in both Dark and Light Mode (plus whether the `Save` / `Discard` button widths, contrast, and spacing look right).

**Note** — Uncommitted above `1c73aaa` on `step-2e-swipe-close` pending human check / commit request.

**Next** — Step 3: Disk sync (see Current state).

## Step 2e follow-up · Compact Liquid Glass Save / Discard capsules · 2026-11-22

**Human request** — Commit the sliding Save / Discard change first (`dde1f63`), then refine the Save / Discard buttons to look more native and a bit smaller following Apple design guidelines.

**Changes**
- Committed prior step on `step-2e-swipe-close` as `dde1f63` (`"Step 2e follow-up: Moving swipe highlight and inline Save/Discard actions"`).
- `Sources/Pre/SwipeController.swift` (`SwipeActionMetrics`) — Reduced button size to compact macOS control proportions: `saveWidth = 46`, `discardWidth = 58`, `buttonHeight = 24`, `buttonGap = 5`, `leadingGap = 6` (`buttonsWidth = 109`, `revealWidth = 115`, `7 pt` narrower and `8 pt` shorter than the `32 pt` row pill).
- `Sources/Pre/SmartEntrySidebar.swift` (`SidebarEntryRow`, `SwipeActionButton`) — Replaced the flat `32 pt` `RoundedRectangle(cornerRadius: 8)` fills with macOS 26+ Liquid Glass capsules (`.glassEffect(.regular.tint(...), in: .capsule)` wrapped in `GlassEffectContainer`, `11.5 pt` medium white label, centered vertically inside the `32 pt` row height) while keeping `SwipeActionButton.HitView` for zero selection flash and exact outside-click hit testing. Kept explicit text labels rather than icon-only pills so the destructive **Discard** vs **Save** choice stays unambiguous.
- `.agents/skills/native-editor/SKILL.md` — Updated the swipe-action button metrics and Liquid Glass capsule pattern.

**Verification**
- `scripts/test.sh` — **116 tests in 14 suites passed**.
- `scripts/build-app.sh` — built and signed `build/Pre.app` with `"Pre Local Signing"`.
- `git diff --check` — clean.
- Verified in signed `build/Pre.app` (`build/screenshots/step-2e-actions/glass-01..05*.png`): checked Dark Mode (gray pill, blue pill, `-55 pt` mid-swipe, unselected row + clicking Discard) and Light Mode (`-NSRequiresAquaSystemAppearance YES`); buttons show native Liquid Glass specular rims, crisp white contrast in both appearances, clean separation from the `32 pt` blue selection pill, and more visible filename width.

**Needs human check**
- Confirm the `24 pt` Liquid Glass capsule size, spacing, and text vs icon preference on the Mac in both Dark and Light Mode.

**Note** — Uncommitted above `dde1f63` on `step-2e-swipe-close` pending human review.

**Next** — Step 3: Disk sync (see Current state).

## Step 2e follow-up · Swipe-close performance isolation & boundary separator fix · 2026-11-22

**Human request** — Commit the compact Liquid Glass Save / Discard capsule refinement (`97358cc`), then investigate and fix two issues: (1) swipe to close an entry when multiple entries are present lags for unusually long, and (2) closing the first dynamic entry makes the separator out of place.

**Changes**
- Committed prior step on `step-2e-swipe-close` as `97358cc` (`"Step 2e follow-up: Compact Liquid Glass Save/Discard swipe capsules"`).
- **Issue 2 (separator out of place on closing the first dynamic entry)**:
  - Root cause: during `NSTableView`’s animated removal of the first dynamic entry, the departing row stays mounted with its old SwiftUI `.onGeometryChange` closure (`entry.id == list.recent.first?.id` still true), slides upward by 32 pt past the persistent section, corrupts `gap` to negative (`-9.5` / `-6.75`), and then fires `.onDisappear` (clearing `lower`), locking the divider upward inside the last persistent row (`245.0 pt` -> `229.0 pt`).
  - `Sources/EditorCore/SidebarList.swift` (`SidebarSeparatorPosition`) — Pure value model tracking live `upperID`/`lowerID` and `reportedUpperID`/`reportedLowerID`, ignoring geometry updates and `onDisappear` from departing/non-edge IDs, rejecting non-positive gaps, and supporting `dropStaleUpperIfUnreported()` / `dropStaleLowerIfUnreported()`.
  - `Sources/Pre/SmartEntrySidebar.swift` (`SmartEntrySidebar`, `SeparatorLineGeometry.Line`) — Wired `Line` to `SidebarSeparatorPosition`, switched row `.onGeometryChange` to `CGFloat?` returning `nil` for non-edge rows (skipping `frame(in: .global)` reads on non-edge rows), and called `dropStaleUpperIfUnreported()` / `dropStaleLowerIfUnreported()` on boundary ID changes.
  - `Tests/EditorCoreTests/SidebarCloseTests.swift` — Added 4 Swift Testing unit tests covering closing the first dynamic entry with departing-row animation + `onDisappear`, hiding the last persistent entry, off-screen scrolling, and unreported new edges.
- **Issue 1 (swipe-close lag with multiple entries)**:
  - Root cause: `SwipeController` published high-frequency trackpad `offset`, `progress`, `swipingID`, `leftSwipingID`, `revealedCloseID`, `popup`, and `mainAreaFrame` on one `ObservableObject` observed by `WorkspaceWindow`, all `N` `SidebarEntryRow`s, `MainAreaTree` (all open panes + `FileExplorer`), `TitlebarContent`, and `@FocusedObject` `CloseAndSaveCommands` (rebuilding the macOS menu bar on every trackpad scroll pixel), causing ~21–24 ms main-thread stalls (`1,560` row body evaluations per 60-event swipe). `WorkspaceWindowModel.keyResponderChanged` also wrote `@Published keyResponderFrame` and `isSidebarFocused` unconditionally on every swipe `.began` and row mount, and every non-edge sidebar row ran `.onGeometryChange` computing `frame(in: .global)`.
  - `Sources/Pre/SwipeController.swift` — Split published state into focused sub-objects: per-row `RowState` (`rowState(for:)`, pruned when idle above 64 entries), `SelectionState`, `PopupState`, `LayoutState`, and `CommandState` (updating `isPopupPresented` only on popup open/close), with `!=` guards on all mutations.
  - `Sources/Pre/WorkspaceWindow.swift` — Removed `.environmentObject(swipe)` and isolated `displayedSelection` into a `SidebarColumn` wrapper observing only `swipe.selectionState`; passed `swipe.popupState` and `swipe.layoutState` to `MainAreaTree`, `swipe.layoutState` to `TitlebarContent`, and `.focusedSceneObject(swipe.commandState)` to commands; guarded `keyResponderFrame` and `isSidebarFocused` with `!=`.
  - `Sources/Pre/SmartEntrySidebar.swift`, `Sources/Pre/MainAreaTree.swift`, `Sources/Pre/TitlebarDragArea.swift`, `Sources/Pre/WorkspaceCommands.swift` — Switched each view/command to observe only the focused sub-object it needs.
- `.agents/skills/native-editor/SKILL.md` — Recorded both the departing `NSTableView` boundary-row separator bug and the `SwipeController` state-isolation pattern.

**Verification**
- `swift build` — passed.
- `scripts/test.sh` — **120 tests in 14 suites passed** (0.041s), including all 4 new `SidebarSeparatorPosition` tests.
- `scripts/build-app.sh` — built and signed `build/Pre.app` with `"Pre Local Signing"`.
- `git diff --check -- Sources/ Tests/` — clean.
- Verified in signed `build/Pre.app`:
  - `midTask` fixture: separator measured at exact `y = 245.0 pt` (px 490) before close, during held slot, after slot collapse (`Tokens.swift` sliding up), and after `⌘Z` undo (previously jumped 16 pt up to `229.0 pt`); hiding the last persistent entry (`swift build`) cleanly moved the separator to `y = 211.5 pt` between `zsh` and `Lexer.swift`.
  - `overflow` fixture: scrolling down (`scroll-sidebar.swift -300`) hides the separator cleanly; scrolling back (`+300`) restores it centered in the gap. Right-swipe popup updates `File` menu to `Close Popup` + enabled `Expand Popup to View`; pressing `Esc` restores `Close View` and disables `Expand Popup to View`.
  - 25-row / multi-pane `MultiTest` workspace: 60-step left swipe on the first dynamic entry closes smoothly and keeps the separator centered; left-swiping a selected row moves the blue selection highlight pill cleanly; left-swiping a dirty file reveals the compact Liquid Glass `Save` / `Discard` capsules cleanly and `Esc` snaps back.

**Needs human check**
- Confirm physical 120 Hz trackpad feel when swiping to close with many entries and panes open.
- Confirm whether the intentional held empty slot (`DESIGN.md §2` keeps a closed row’s blank slot until the pointer moves > 8 pt so immediate right-swipe undo cannot hit a neighbor) is also part of what felt like lag, or if it feels right now that per-frame lag is gone.

**Note** — Uncommitted above `97358cc` on `step-2e-swipe-close` pending human check / commit request.

**Next** — Step 3: Disk sync (see Current state).

## Step 2e follow-up · Immediate collapse on swipe-left close (remove held slot & right-swipe undo) · 2026-11-22

**Human request** — Commit the separator and swipe-isolation fixes (`97bb384`), then eliminate the multi-second delay before a swipe-closed entry collapses (caused by the held empty slot waiting for pointer movement > 8 pt) and remove right-swipe-to-undo from the plan and design.

**Changes**
- Committed prior step on `step-2e-swipe-close` as `97bb384` (`"Step 2e follow-up: Isolate swipe state and fix sidebar separator position"`).
- `PLAN.md`, `DESIGN.md` — Removed right-swipe-to-undo and the held empty slot; closing from the sidebar collapses immediately and is undone with `⌘Z`.
- `Sources/EditorCore/SidebarClose.swift`, `Sources/EditorCore/SidebarList.swift`, `Sources/EditorCore/SwipeTracker.swift` — Removed `holdsSlot`, `canSwipeUndo`, `releaseSlot()`, `endSwipeUndo()`, `SidebarList.slotID`, and `CardSwipeTarget.undoClose`. `SidebarClose.close(_:index:area:recents:)` removes the entry from `SidebarList` immediately while recording it for `⌘Z` undo.
- `Sources/Pre/SidebarCloseUI.swift`, `Sources/Pre/WorkspaceWindow.swift`, `Sources/Pre/SwipeController.swift`, `Sources/Pre/SmartEntrySidebar.swift` — Removed pointer/key slot-hold monitors (`slotMonitor`, `slotPointer`, `watchPointerForSlot`, `isSlot`). On a committed left swipe, `SwipeController.finish` sets `RowState.isClosing = true` (`offset = -420`) inside `withAnimation(Motion.layout)` while removing the entry immediately so it glides left and fades as rows below slide up right away; `undoSidebarClose()` calls `clearClosingRow` in case `⌘Z` runs mid-animation.
- `Tests/EditorCoreTests/SidebarCloseTests.swift` — Updated tests for immediate removal and `⌘Z` undo (115 tests total).
- `.agents/skills/native-editor/SKILL.md` — Updated the swipe-close notes to reflect immediate collapse and `RowState.isClosing`.

**Verification**
- `swift build` — passed.
- `scripts/test.sh` — **115 tests in 14 suites passed** (0.043s).
- `scripts/build-app.sh` — built and signed `build/Pre.app` with `"Pre Local Signing"`.
- Verified in signed `build/Pre.app` (`midTask` fixture): left-swiping `Lexer.swift` without moving the pointer afterwards collapses the row immediately (`Tokens.swift` moves up within 0.35s, separator stays centered between `swift build` and `Tokens.swift`); right-swiping blank sidebar area does not undo; `⌘Z` restores `Lexer.swift` cleanly in its original position.

**Needs human check**
- Confirm physical trackpad feel of immediate swipe-left close collapse and `⌘Z` undo with multiple entries.

**Note** — Uncommitted above `97bb384` on `step-2e-swipe-close` pending human check / commit request.

**Next** — Step 3: Disk sync (see Current state).

## Step 2e follow-up · Audit and cleanup of outdated or redundant fixes · 2026-11-22

**Human request** — Commit the immediate swipe-close collapse (`6d7690c`), then check the branch for outdated or unuseful fixes.

**Changes**
- Committed prior step on `step-2e-swipe-close` as `6d7690c` (`"Step 2e follow-up: Collapse swipe-closed rows immediately and remove right-swipe undo"`).
- Audited `main..6d7690c` and cleaned up 6 outdated/redundant leftovers from the removed held-empty-slot era:
  1. `Sources/EditorCore/SidebarClose.swift`, `Tests/EditorCoreTests/SidebarCloseTests.swift`, `Sources/Pre/SidebarCloseUI.swift`, `Sources/Pre/WorkspaceWindow.swift` — Removed unused `SidebarClose.Record.index`, the `index:` parameter on `SidebarClose.close(_:area:recents:)`, the wasted `sidebarList(source: sourceName)` build inside `WorkspaceWindowModel.close(_:)` (replaced by a direct `isVisibleInSidebar(_:)` guard), and the now-unused `WorkspaceWindowModel.sourceName` property.
  2. `Sources/Pre/SwipeController.swift` — Extracted a single `beginClosingRow(_:)` helper used by both clean swipe-close (`finish`) and inline `Save`/`Discard` close (`performSaveRevealedClose` / `performDiscardRevealedClose`), removing the leftover `finishRevealedClose(for:)` `DispatchQueue.main.async` next-turn snap-back workaround.
  3. `Sources/Pre/SwipeController.swift` — Replaced the leftover `isInteractionDisabled`/`revealedCloseID` check in `rowFrames` with `!closingRowIDs.contains(id)`.
  4. `Sources/Pre/SwipeController.swift`, `Sources/Pre/SmartEntrySidebar.swift` — Cached `weak var sidebarTable: NSView?` in `SwipeController` via `registerSidebarRow(_:)` (and `window.didSet`) so `refreshSidebarFocus()` fires once when the sidebar table mounts instead of dispatching asynchronously on every row mount/scroll-in and calling `refreshSidebarFocus()` on every swipe `.began`; `isSidebarResponder(_:)` now uses the cached table in O(1).
  5. `Sources/Pre/SidebarCloseUI.swift`, `Sources/Pre/WorkspaceWindow.swift` — Removed duplicate `syncSelectionAfterClose()` and exposed `syncSelection()` internally.
  6. `Sources/Pre/WorkspaceWindow.swift` — Updated the stale comment on `refreshEntries()` that still referenced an empty slot.
- `.agents/skills/native-editor/SKILL.md` — Updated the swipe-close notes to match `beginClosingRow(_:)`, `closingRowIDs`, and cached `sidebarTable` focus refresh.
- Confirmed recent structural fixes remain useful and intentionally kept them: `SwipeController` sub-object state isolation (`RowState`/`SelectionState`/`PopupState`/`LayoutState`/`CommandState`), `SidebarSeparatorPosition` + non-edge `nil` `.onGeometryChange`, `!=` guards on `keyResponderFrame`/`isSidebarFocused`, and `SwipeDebug`.

**Verification**
- `swift build` — passed.
- `scripts/test.sh` — **115 tests in 14 suites passed** (0.045s).
- `scripts/build-app.sh` — built and signed `build/Pre.app` with `"Pre Local Signing"`.
- `git diff --check` — clean.
- Verified in signed `build/Pre.app`:
  - `midTask` fixture: clicking `Lexer.swift` and holding a `-40 pt` left swipe moves the **accent blue** selection pill with the row (confirming cached `sidebarTable` + one-shot `refreshSidebarFocus()` sets `isSidebarFocused = true`); full `-90 pt` left swipe closes and collapses immediately with the separator centered; `⌘Z` restores `Lexer.swift` in place.
  - Dirty file (`hello.txt` in a temp folder): editing, left-swiping to reveal `Save` / `Discard`, and clicking `Save` writes `"hello world"` to disk and closes both the view and sidebar row cleanly.

**Needs human check**
- Confirm physical trackpad feel of immediate swipe-left close and inline Save/Discard glide-out close.

**Note** — Committed on `step-2e-swipe-close` and fast-forward merged into `main`.

**Next** — Step 3: Disk sync (see Current state).

## Step 5 · Bound tracker history and handle ECHILD · 2026-11-22

**Request** — Fix the remaining minor Step 5 review items (`WorkspaceProcessTracker.statesByID` growing without bound, and `ECHILD` from `waitpid` reported as `.exited(0)`).

**Changed**
- `Sources/EditorCore/ProcessRunner.swift`: bounded `WorkspaceProcessTracker` finished-run state retention with `maxFinishedHistory` (default `64`, FIFO eviction, never evicting active runs), switched `runningIDs`/`hasRunningProcesses` to read `runsByID`, added `ProcessOutcome.exitStatusUnavailable(String)`, and routed `ECHILD` / missing `rawOutcome` through `markReapedLocked` -> `.exitStatusUnavailable` instead of `.exited(0)`.
- `Sources/EditorCore/ShellEnvironment.swift`: handled `.exitStatusUnavailable` in `ShellEnvironment.capture` and `ToolResolver.resolve`.
- `Tests/EditorCoreTests/ProcessRunnerTests.swift`: added `workspaceTrackerBoundsFinishedStateHistoryWithoutEvictingActiveRuns` and `reapingAlreadyReapedChildReportsExitStatusUnavailableInsteadOfSuccess`.

**Verification** — `scripts/test.sh` passed all 179 tests in 19 suites (0.82 s); `swift build` succeeded with zero new warnings.

**Note** — Commit `e36d767` ("Shell integration.") is still in git history without "Step 5" in its message; the follow-up fixes remain uncommitted in the working tree until the human asks to commit (at which point either amend `e36d767` or name Step 5 in the follow-up commit).

**Next** — Begin PLAN.md step 5b as described in Current state.

## Step 5b · Custom languages and themes · 2026-11-22

**Request** — Continue planned step 5. The process runner was complete and Current state pointed to 5b.

**Changes** — `EditorCore/SyntaxTheme.swift` decodes appearance pairs, resolves kind fallback and loads files independently. `Pre/SyntaxPreferences.swift` watches global syntax files and supplies one dynamic AppKit color per kind. WorkspaceWindowModel reloads language registries for its main folder and refreshes existing layout managers. Language diagnostics appear below the workspace, theme diagnostics in Settings. See `docs/syntax.md` for both formats.

**Verification** — `scripts/test.sh` passed 181 tests. `scripts/build-app.sh` produced a signed bundle. In the bundled app, opened a temporary workspace with ⌘O, opened sample.md, then dropped a global language definition, a workspace Swift extension and an appearance-paired theme. Used `scripts/capture-window.sh /tmp/pre5after.png 245,85,480,120` and counted colored pixels in the editor. The fence changed from 0 to 2,970 purple pixels after the language arrived. Selecting the theme produced 3,755 magenta pixels in dark appearance and 3,270 green pixels in light appearance. Selecting Built-in in light appearance removed all green pixels. Restored the original dark appearance. A malformed workspace definition surfaced its filename and JSON error while highlighting stayed active. Edited and saved the buffer, renamed it to the custom extension, then to Swift. Its repeated custom tokens colored in both files. Removing the Swift extension definition reduced the measured purple pixels from 2,118 to 0. Removed the two temporary global definitions.

**Needs human check** — Subjective palette legibility on real projects, carried forward.

**Note** — Theme choice is global by filename. The main workspace's language definitions apply to its reference files too.

**Next** — Begin PLAN.md step 6 with Git status and diff parsing in EditorCore, then verify the Changes view and sidebar badges against the scratch-repo cases in the plan.

## Step 6 · Read-only Git status and diffs · 2026-11-22

**Request** — Proceed to the next step in Current state.

**Changed** — EditorCore/GitStatus.swift parses NUL-delimited porcelain v2 status and branch records, consuming the extra source path for renames. Pre/GitWorkspace.swift loads status and five recent commit subjects, groups conflicts separately, identifies detached HEAD by abbreviated object ID, and loads patches on demand. WorkspaceWindow, MainArea and the sidebar connect results to each main folder. Changes, commit and diff views initially replace the focused pane; the existing placement memory applies afterward.

**Verified** — `scripts/test.sh` passed 182 tests, including a new fixture with mixed index/worktree state, detached HEAD, conflict, dash, leading space and newline paths. `scripts/build-app.sh` signed the bundle. Opened a scratch repo with ⌘O and Changes with ⌘2. Accessibility reported three changed files for four list rows. The two dual.txt buttons matched `git diff --cached -- dual.txt` and `git diff -- dual.txt`; the rename matched `git diff --cached -- old.txt new.txt`. Checked an untracked file beginning with a dash, the MM file badge, a recent commit and a diff popup. An external file creation updated the count without refocusing. Opening a plain folder showed only its folder entry. Opening a nested folder displayed the parent repo's branch, Ahead 0 Behind 0 and changes; creating a sibling file refreshed its list.

**Note** — Refresh on open, window activation, disk events and tracked command completion. Git reads bypass the command-completion refresh to avoid recursion and suppress optional locks. Rendered patch previews stop at 512 KB; the process runner still buffers full output. Large-repo resource usage has not been measured. Step 5b formats and fallback remain documented in docs/syntax.md.

**Next** — Begin step 7 with staging and unstaging from Changes and verify both sides of a partially staged file after each operation.

## Step 6 follow-up · Commit sidebar labels

**Request** — Remove Git hashes from the sidebar.

**Changed** — GitWorkspace and SidebarFixtures supply subject-only commit rows, and SmartEntrySidebar drops the inline commit detail.

**Verified** — Ran `scripts/build-app.sh`, opened the scratch repo in the signed bundle, and inspected the sidebar through Accessibility. The row read “Initial fixture”. Clicking it opened the matching commit and patch.

**Next** — Begin PLAN.md step 7 with staging and unstaging in Changes.

## Agent task completion · 2026-11-22

The human requested that agents always quit Pre at task completion. Added the rule to AGENTS.md. Verified with `pgrep -x Pre` that Pre was closed.

**Next** — Begin step 7 as described in Current state.

## Step 6 follow-up · Standard Git colors · 2026-11-22

**Request** — "check the git implementation and add standard git colors to sidebar, diff etc."

**Changed** — `Sources/EditorCore/GitColors.swift`: `GitPatchColors.tones` gives each `git diff`/`git show` line git's default role (bold meta for file headers, cyan `@@ … @@` without the function context, green `+`, red `-`, yellow `commit <hash>`), tracking header vs hunk so a removed `-- x` line stays red. `GitStatusColors.columns` draws porcelain `XY` like `git status --short`: index column green, worktree red, unmerged pairs and `??` red, `.` blank. `Sources/Pre/GitWorkspace.swift`: `GitColors` (adaptive light/dark), `GitStatusLabel` (sidebar file badges, white on a selected row; compact single-side letters in Changes rows), and patches rendered as an `AttributedString`.

**Verified** — `scripts/test.sh`: 185 tests passed (3 new in `GitColorsTests`). `scripts/build-app.sh`, opened a scratch repo (`MM dual.txt`, ` D gone.txt`, `?? -new.txt`) in dark mode: Changes showed green M under Staged, red M and D under Unstaged, red ?? under Untracked; the unstaged dual.txt diff showed bold headers, cyan hunk header, green `+d`; the `init` commit showed a yellow commit line. Removed-line red is covered by tests only. After the letter-color change, a staged rename showed a blue R, an unstaged edit a yellow M, a deletion a red D and the untracked file a green ??.

**Note** — The human asked for M in yellow: status letters are colored by letter (M/T yellow, A/C/?? green, D red, R blue, unmerged red), not git's staged-green/unstaged-red columns. Not checked: light mode, sidebar file badges on screen (same `GitStatusLabel`), patches near the 512 KB limit (per-line attributed runs may be slow).

**Next** — Unchanged: begin step 7 (staging and unstaging from Changes).

## Step 6 follow-up · File changes toggle · 2026-11-22

**Request** — "give every file view with changes a titlebar icon to toggle to changes view"

**Changed** — `EntryCard` header (`Sources/Pre/PopupLayer.swift`) shows a ± button (`plusminus.circle`, "Show Changes"; `doc.text`, "Show File" while toggled) on any file view or popup whose file in the main folder Git reports as changed. `WorkspaceWindowModel.changesShown` / `hasGitChanges` / `showsChanges` / `toggleChanges`; toggles are pruned on each Git refresh once a file has no changes. `MainArea` swaps the editor for `FileChangesView` (`GitWorkspace.swift`): `git diff -M HEAD -- [original] path` (staged and unstaged together, renames followed), or `--no-index /dev/null path` for untracked files and repos without a commit. `GitWorkspace.change(for:)` looks a file up by absolute path; `PatchText` is shared with diff and commit views.

**Verified** — `swift build`; `scripts/build-app.sh`. Scratch repo with `RM dual.txt -> moved.txt`: moved.txt's view showed the button; clicking it showed the rename header, `-b`/`+B` (staged) and `+d` (unstaged) in git colors; the button became a document icon. Committing externally (`git commit`) returned the view to the editor and removed the button. A clean file (DESIGN.md in this repo) showed no button.

**Note** — No menu or keyboard equivalent for the toggle yet. The toggle swaps the text view out; the buffer (edits, undo) lives in the model, but switching with unsaved edits was not exercised. Driving: `osascript … quit` returns before Pre exits; wait (`while pgrep -x Pre; do sleep 0.3; done`) before rebuilding and `open`, or `open` reactivates the stale process.

**Next** — Unchanged: begin step 7 (staging and unstaging from Changes).

## Step 6 follow-up · Changes rows open files with changes showing · 2026-11-22

**Request** — "clicking an item in the changes view should now open the corresponding file toggled to changes"

**Changed** — `WorkspaceWindowModel.changedFileEntry` (respells the repository path under the main folder, comparing symlink-resolved paths so `/private/tmp` and `/tmp` agree) and `openChanges(of:asPopup:)` (marks the entry in `changesShown`, then `openFile` or records it and presents a popup). Changes rows in `GitWorkspace.swift` call it; the row context menu keeps "Open as Popup" (now the file with changes showing) and adds "Open Staged/Unstaged/… Diff" for the side-specific diff entry. Files outside the main folder (repo root above it) fall back to the diff entry.

**Verified** — `scripts/build-app.sh`; scratch repo with ` M moved.txt` and `?? fresh.txt`. Clicking fresh.txt in Changes opened the fresh.txt file entry (sidebar row with green ??) showing its `+z` patch with the "Show File" icon; clicking that icon showed the editor with `z`.

**Note** — Not exercised: the context-menu items and the outside-main-folder fallback. A Pre started by someone else between agent runs also yields a stale binary; compare `ps -o lstart= -p $(pgrep -x Pre)` with the binary's mtime when behavior looks old.

**Next** — Unchanged: begin step 7 (staging and unstaging from Changes).


## Step 6 follow-up · File explorer Git status notation · 2026-11-22

**Request** — "make file explorer view show the same file changes notation as in sidebar"

**Changed** — `Sources/Pre/GitWorkspace.swift`: added `GitWorkspace.badge(for:)` sharing a single parent-symlink-resolving path lookup with `change(for:)`; `Sources/Pre/WorkspaceWindow.swift`: `gitFiles` now calls `git.badge(for:)`. `Sources/Pre/FileExplorer.swift`: `FileExplorer` looks up `git?.badge(for: row.node.url)` for the main folder (never reference folders or prototype fixtures), and `FileExplorerRow` renders the trailing `GitStatusLabel` with `.isStaticText` accessibility (`Git status …`) and white emphasis when selected in the focused list (`keyResponderFrame` inside `listFrame` while `.controlActiveState == .key`, since default macOS `List` rows do not set `backgroundProminence = .increased`).

**Verified** — `scripts/build-app.sh`. In `build/Pre.app` with scratch repo `/tmp/pre-explorer-git` (`MM dual.txt`, `R  old.txt -> moved.txt`, ` M sub/nested.txt`, `?? fresh.txt`, clean `clean.txt`): Accessibility reported `AXStaticText` `Git status MM`, `Git status .?`, `Git status R.`, and none for `clean.txt`; expanding `sub` showed `Git status .M` on `nested.txt`; modifying `clean.txt` externally updated it live to `Git status .M`; cropped captures confirmed aligned trailing badges, white `R` on the active blue selection highlight, and blue `R` on the gray highlight after Escape. Adding dirty Git repo `/tmp/pre-explorer-ref` as a reference folder showed `ref.txt` with no Git badge. Quit Pre and verified `pgrep -x Pre` exited cleanly.

**Needs human check** — Explorer Git badges in light mode and inside a narrow popup.

**Note** — Default-style SwiftUI `List` rows on macOS 27 draw an accent blue selection pill without setting `EnvironmentValues.backgroundProminence` to `.increased`; tracking focus via `window.keyResponderFrame` against `listFrame` with `controlActiveState == .key` gives accurate white-on-blue emphasis.

**Next** — Unchanged: begin step 7 (staging and unstaging from Changes).


## Popup motion feasibility assessment · 2026-11-22

**Request** — Assess switching the shaky popup animation to Core Animation.

**Assessment** — Reviewed PopupMotion, popupCard and PopupRowLabel in Sources/Pre/MainAreaTree.swift and Sources/Pre/PopupLayer.swift against the native-editor popup notes. The label and card can receive different progress during release. Explicit layer animation could avoid repeated card layout, with extra work for interruption and landing on live content. Source review only. Quit Pre with osascript and verified `pgrep -x Pre` returned no process.

**Needs human check** — Identify whether the visible shake occurs during tracking, release or landing on a physical trackpad.

**Next** — If popup work is prioritized, capture a Projects opening swipe and compare the card edge, title and first list row through release and landing; use the observed discontinuity to choose between synchronizing the label and prototyping layer motion. Otherwise resume step 7 above.

## Popup row snap · revert assessment

The human confirmed the row still snaps. Reviewed `git log -S'private struct PopupMotion'` and the before/after capture notes for 4639072. The original comparison predates bounce-free motion and changed two variables together. No app change or new capture.

**Next** — If pursuing the snap, A/B only PopupMotion with the same swipe, the scale cap and current release timing; compare the row’s position relative to the card at landing. Confirm the preferred result on a physical trackpad.

## Experiment · Core Animation popup opening (`experiment/popup-core-animation`) · 2026-11-22

**Request** — Diagnose why the Files popup animation still wiggled at the end, try Core Animation consistently across popup types on a separate branch, then scope Core Animation strictly to opening a popup while keeping the original SwiftUI animation for expanding a popup to a view.

**Changed**
- `Sources/Pre/SwipeController.swift` — Added `Popup.isOpeningWithCA`, `Popup.MotionSpec`, `Motion.SpringParameters` (critically damped `bounce = 0` spring matching SwiftUI `Motion`, `initialVelocity` capped at `2π/duration`, `animation.duration = settlingDuration * 1.2`), and `finishOpeningAnimation(id:)`. Sidebar right-swipe (`track`) and sidebar `"Open as Popup"` (`presentPopup(fromPane: false)`) set `isOpeningWithCA = true`; opening from a docked pane (`fromPane: true`) leaves it `false`. User clicks, non-Escape keys, popup swipes, or drags during the opening tail hand off immediately to the live SwiftUI `EntryCard`.
- `Sources/Pre/PopupLayer.swift` — Extracted shared `EntryCardContent` used by both the original SwiftUI `EntryCard` and the new `CoreAnimationPopupOpener` (`CoreAnimationPopupOpenerHost` wrapping `shadowLayer`, `clipView`, `contentScaleView` → `NSHostingView<AnyView>`, `borderLayer`). Every entry kind opens through `CoreAnimationPopupOpener` at fixed `target.size` with GPU scaling and hands off to `EntryCard` on completion (`onOpenFinished`).
- `Sources/Pre/MainAreaTree.swift` — Kept `PopupMotion` and standard `EntryCard` for settled popups, expanding a popup to a view (`Motion.layout`), pane-to-popup transitions, and docked views. While `openingWithCA` is true (and `!reduceMotion`), hides the pre-warmed live `EntryCard` (`opacity(0)`, `deferNativeEditor: true`) at `target` beneath `CoreAnimationPopupOpener` and swaps with animations disabled on completion.
- `Sources/Pre/MainArea.swift` — Forwarded optional `openWindowAction` into `MainArea`/`HomeView` for the nested host and added `deferNativeEditor` so `FileEditor`'s shared `NSScrollView` (`FillView`) stays owned by `CoreAnimationPopupOpener` until handoff.
- `Sources/Pre/FileExplorer.swift` — Replaced `.onGeometryChange` `.global` frame reading with `WindowFrameReader` (window `contentView` coordinates) so focus/selection badge emphasis works inside both nested and direct hosts.

**Verified**
- `scripts/build-app.sh` succeeded cleanly (signed with "Pre Local Signing").
- `scripts/test.sh` — 185 tests in 20 suites passed.
- 60 fps 8× slow-motion (`-PreAnimationScale 8`) in `build/Pre.app`:
  - Files popup open via `CoreAnimationPopupOpener`: smooth monotonic sub-pixel scaling (`+0.00..+0.04 px/frame`) across the spring tail with zero `NSTableView` row re-tiling jumps and zero `±1 px` oscillations; handoff to live `EntryCard` matched border/header/divider at `0.0 px` and list rows at `dy = 0 px` (`~0.16 pt` subpixel glyph anti-aliasing shift).
  - Expand to view (`⌘↩`) at 8× slow-motion: 50 smooth distinct motion frames (`R: 1640 → 2178`, `B: 1216 → 1418`) driven by the original SwiftUI `Motion.layout` animation.
- Restored `.pre/main-area.json`, removed `/tmp` capture/script artifacts, quit Pre and verified `pgrep -x Pre` returned no process.

**Needs human check** — Physical trackpad test of `build/Pre.app` across Files, Changes, File Editor, and Home popups: opening swipe/release, mid-open `Esc`/cancel, handoff seam at rest, expanding a popup (`⌘↩` / button / right-swipe on popup), dismissing an already-open popup, and light/dark appearance. (Note: the 1× automated multi-entry sweep was skipped after an unrelated Zed process termination while driving synthetic events, so `FileEditor`/`Changes`/`HomeView` handoff on this narrowed revision still needs a quick human look.)

**Note** — Keeping `CoreAnimationPopupOpener` strictly for sidebar-to-popup opening avoids wrapping docked panes in nested `NSHostingView`s and preserves the exact original SwiftUI `Motion.layout` expansion animation.

**Next** — Human review of `build/Pre.app` on branch `experiment/popup-core-animation`; commit/merge if approved, or resume PLAN.md step 7 on `main`.

## Experiment · Fast-swipe popup zoom fix (`experiment/popup-core-animation`) · 2026-11-22

**Request** — Commit the Core Animation popup opening step first, then fix fast sidebar swipes sometimes losing their zoom animation so the zoom animation always plays.

**Changed**
- Committed `ea725e6` (`Experiment: Core Animation popup opening`).
- `Sources/Pre/PopupLayer.swift` — Added `sourceFrame` to `PopupOpenPresentation` and fixed `CoreAnimationPopupOpenerHost.ContainerView`: kept `clipView.frame` in sync with `localFrame` instead of fighting AppKit's layer sync with `fullSize`, tracked `lastAppliedState` so `liveState(fallback:)` only reads `presentation()` when `isAnimating == true`, handled first-mount / pre-window transitions via `pendingAnimation` starting from `sourceFrame` (`fraction = 0`) upon `viewDidMoveToWindow()`, committed model values before adding `CAAnimation`s, and added explicit `onOpenFinished` fallback when no animation is needed.
- `Sources/Pre/SwipeController.swift` — Rate-limited upward `popup.fraction` growth while tracking (`maxTrackingGrowthRate = 4.0` fractions/s, pull-backs uncapped) so a fast flick cannot teleport to `1.0` in a single event before release; kept flick speed in `finish` when `fraction < 1`; batched `isTracking = false`, `fraction = 1`, and `motion` into a single update; added `overrideFrom` to `Motion.springParameters(for:overrideFrom:)`.
- `Sources/Pre/MainAreaTree.swift` — Passed `sourceFrame: popup.sourceFrame` into `PopupOpenPresentation` and keyed `CoreAnimationPopupOpener` with `.id(popup.id)`.

**Verified**
- `scripts/build-app.sh` succeeded cleanly (signed with "Pre Local Signing").
- Reproduced the exact bug in `build/Pre.app` (`-PreSidebarFixture overflow -PreAnimationScale 8`) with a 1-step 300 pt flick (`swift scripts/swipe.swift 55 62 300 0 1`): before the fix, `start == end == (0, 0, 760, 560)` (`growingFrames=1`); after the fix, `53` smooth zoom frames (`R: 458 → 662 → 668 → … → 1582`).
- Tested a 0 ms burst (`began` + `changed(dx=400)` + `ended` back-to-back): `pendingAnimation` fired in `viewDidMoveToWindow()` from `sourceFrame` (`sf=0.0 → ef=1.0`), producing `50` smooth zoom frames (`R: 458 → 1588`).
- Quit Pre and verified `pgrep -x Pre` returned no process.

**Outcome** — Human confirmed no issues on physical trackpad; committed and merged `experiment/popup-core-animation` into `main`, and folded the Core Animation/AppKit findings into `.agents/skills/native-editor/references/sidebar-swipes-popups.md`.

**Note** — Never leave a layer-backed `NSView`'s `.frame` at `fullSize` while mutating `.layer.bounds`/`.layer.position` to a smaller rect: AppKit resyncs `layer` back to `view.frame` on window attachment/layout, erasing the starting geometry on fast gestures.

**Next** — Resume PLAN.md step 7 (staging and unstaging from Changes).

## Step 5 fix review · 2026-11-22

**Request** — Check the uncommitted fixes to the shell integration review.

**Verification** — `scripts/test.sh` passed 172 tests in 19 suites, including the five new runner tests. Inspected WorkspaceWindow.swift, WorkspaceRegistry.swift and UnsavedChangesUI.swift. Closing a window removes its runs from quit tracking before escalation completes, runProcess bypasses the tracker, and structured task cancellation does not bound run.wait() by the specified quit deadline. AppKit termination was reviewed by inspection.

**Next** — Address workspace run ownership through teardown and verify that closing a window then immediately quitting still waits for its stubborn child to exit.

## Step 5 shutdown fix review

**Request** — Check the shutdown fixes.

**Verification** — `scripts/test.sh` passed all 175 tests in 19 suites. The three added tests cover transferring cancelling runs, tracking buffered commands and releasing the wait at its deadline. Traced window close and quit through WorkspaceRegistry and PreAppDelegate. The delegate discards the timeout result and replies true even when cleanup is incomplete. The AppKit delegate path was inspected in source.

**Next** — Handle a false cancellation result in PreAppDelegate and verify that a timed-out quit leaves Pre available to finish cleanup and retry.

## Step 5 quit timeout recheck

**Request** — Check the final shutdown fix again.

**Verification** — `scripts/test.sh` passed 175 tests in 19 suites. Inspected PreAppDelegate.applicationShouldTerminate in Sources/Pre/UnsavedChangesUI.swift. A timeout clears the in-progress flag before declining termination, allowing another quit request to reevaluate active runs. The delegate interaction was verified by inspection.

**Next** — Begin PLAN.md step 5b as described in Current state.

## Step 5 commit review (`204da31`) · 2026-11-22

**Request** — "check the last commit on the implementation of step 5".

**Verification** — `scripts/test.sh`: 175 tests in 19 suites passed. `swift build` succeeded; its only Swift warnings are the existing ones in `WindowCloseGuard` (`UnsavedChangesUI.swift:149,153`), not in step 5 code. I read `ProcessRunner.swift`, `ShellEnvironment.swift`, `AppEnvironmentStore.swift` and the `Sources/Pre` diff. `/bin/zsh -l -i -c env` returns `PWD`, `OLDPWD` and `SHLVL`, and `env PWD=$HOME make` in the repo printed `PWD=/Users/ccui CURDIR=/Users/ccui/Documents/pre`.

**Findings**
- Bug: `ShellEnvironment.capture` keeps `PWD`/`OLDPWD`/`SHLVL` from the login shell (run in `~`), and `ProcessRequest.mergedEnvironment()` passes them to every child. Tools that read `$PWD` (Make's `$(PWD)`, Node `process.env.PWD`, scripts) see `~` instead of the workspace folder. Fix: drop `OLDPWD`/`SHLVL` at capture, and set `PWD` to the working directory (or remove it) in `validateAndSpawn`, with a test.
- Gap: the login-shell capture and the `ToolResolver` probes use `ProcessRunner.shared` directly, so app quit doesn't track them. Quitting during a slow rc file leaves the shell's process group running.
- Gap: nothing calls `startProcess`/`runProcess` yet, so the `.terminateLater` quit path has only been checked by reading the code. When cancellation times out, quit is declined with no message.
- Minor: `WorkspaceProcessTracker.statesByID` never shrinks. `ECHILD` from `waitpid` is reported as `.exited(0)`. The commit message doesn't name the step.

**Next** — Fix the `PWD` leak in `EditorCore`, adding a test where a child running in a spaced folder sees `PWD` equal to that folder. Then begin step 5b as described in Current state.

## Step 5 · Deferred registration and shell fallback

**Request** — Fix the two remaining review findings. ProcessRunController now starts deferred runs in the awaiting-launch state before publication. ShellEnvironment uses the same shell-state cleanup for capture and fallback. The timeout test supplies stale shell variables and verifies removal and HOME preservation.

**Verification** — `scripts/test.sh --filter 'ProcessRunnerTests|ShellEnvironmentTests'` passed 22 tests. `scripts/test.sh` passed all 177. A standalone Swift probe compiled against temporary source copies inserted a 200 ms pause between registration and startDeferred and cancelled through activeRuns. The prior revision timed out with one registered run. The fix completed with no child PID and zero registered runs.

**Next** — Begin PLAN.md step 5b as described in Current state.

## Step 4c · Extensible highlighting foundation (token kinds, JSON format, registry) · 2026-11-22

**Request** — Implement items 1–3 of the highlighting/theming extensibility refinement (finer `SyntaxKind`s with fallback, JSON `LanguageDefinition` used by built-ins with `extends` and readable errors, and `SyntaxRegistry` replacing static constants) and add a `PLAN.md` step for loading user languages and themes (4–6) after step 5.

**Changed**
- `Sources/EditorCore/SyntaxKind.swift`: 24 dotted token kinds (`comment`, `string`, `number`, `keyword`, `constant`, `type`, `builtin`, `attribute`, `macro`, `variable`, `symbol`, `key`, `section`, `markup.tag`, `markup.attribute`, `markup.entity`, `markup.heading`, `markup.code`, `markup.link`, `markup.marker`, `diff.header`, `diff.range`, `diff.inserted`, `diff.deleted`) with `fallback`, `root` and `resolve(in:)`. All 24 map cleanly to the 8 root kinds so existing colors are unchanged.
- `Sources/EditorCore/LanguageDefinition.swift`: Codable JSON format (`id`, `name`, `extends`, `extensions`, `fileNames`, `aliases`, `interpreters`, `lineComments`, `blockComments`, `strings`, `words`, `prefixes`, `wordCharacters`, `wordStartCharacters`, `options`) with `merged(onto:inheritMatching:)` (reassigned words override their prior kind) and `compile()` returning `LanguageDefinition.Problem` instead of crashing (validating empty patterns, unknown kinds, prefix ASCII/length, escape length and the `< 256` rule limit).
- `Sources/EditorCore/SyntaxLanguage.swift`: `SyntaxLanguage` wraps its resolved `LanguageDefinition`; `SyntaxRegistry` (`SyntaxRegistry.builtIn` plus `init(adding:)`) replaces static lookup tables, resolves `extends` in dependency order (reporting cycles and failed bases cleanly), gives user languages precedence in detection, normalizes leading dots on extensions and case-folded IDs in `named(_:)`, and exposes skipped-definition `problems`.
- `Sources/EditorCore/SyntaxScanner.swift`, `SyntaxHighlighter.swift`, `SyntaxCatalog.swift`: scanners emit all 24 specific kinds; `SyntaxHighlighter` holds its `SyntaxRegistry` and feeds it into `Markup` (`<script>`/`<style>`) and `Markdown` fences (`ScanState.embed` widened to `UInt16` with bounds checks); fixed `classify` returning `(SyntaxKind, Int)?` so `words` of kind `.macro` never advance past word end; added non-ASCII comment/string starter support; converted all 49 built-ins in `SyntaxCatalog` to `LanguageDefinition` values (fixing `on` staying `.keyword` in SQL/C#/Dart/GraphQL and removing `module`/`require` overlap in TypeScript).
- `Sources/Pre/FileBuffer.swift`: `FileBuffer` holds `syntaxRegistry` (default `.builtIn`), passes it to `SyntaxLayoutManager` / `SyntaxHighlighter(language:registry:)`, and colors via `SyntaxKind.root` so appearance is unchanged.
- `Tests/EditorCoreTests/SyntaxLanguageTests.swift`: updated assertions for specific kinds and added tests for `SyntaxKind` fallback/Codable/resolution, all 49 built-ins surviving JSON round-trip with identical tokens and zero duplicate-word collisions, `extends` (including the proposal's JSON example and out-of-order chained `extends`), user overrides feeding HTML `<script>` and Markdown fences, and all 12 invalid-definition error cases.
- `PLAN.md` and `.agents/skills/native-editor/references/text-saving-disk.md`: added step `5b. Custom languages and themes` right after step 5, updated step 4 Done summary, and updated highlighting notes.

**Verification**
- `swift build`: succeeded cleanly with zero warnings in `EditorCore` and `FileBuffer.swift`.
- `scripts/test.sh`: 155 tests in 17 suites passed in 0.51 s (2 MB Swift scan in 0.27 s debug).
- `scripts/build-app.sh`: built and signed `build/Pre.app` (`Pre Local Signing`). Opened `/tmp/PreExtDemo/sample.md` (Markdown heading, inline code, link, and embedded Swift fence with `@MainActor`, `let`, `String?`, `nil`, `// note`, `42`): cropped capture confirmed purple (`# Heading`, `let`, `nil`), red (`` `code` ``), teal (`(https://example.com)`, `String`), orange (```` ```swift ````, `@MainActor`), gray (`// note`) and blue (`42`).

**Needs human check** — None beyond the carried-forward color judgment check.

**Note** — Not committed (commit only when asked). Step `5b` was added rather than renumbering steps 6–17 so existing cross-references in `PLAN.md`, `DESIGN.md` and skills remain intact.

**Next** — Begin PLAN.md step 5 (Process runner) as in Current state.

## Step 5 · Process runner (login-shell environment, Settings PATH override, posix_spawn runner) · 2026-11-22

**Request** — Adopt the two VS Code / Zed login-shell safeguards (sentinel markers around `env -0` and `/dev/null` stdin) and proceed with PLAN.md step 5.

**Changed**
- `Sources/EditorCore/ProcessRunner.swift`: `ProcessRunID`, `ProcessStream`, `ProcessOutcome` (`exited`, `signaled`, `cancelled`, `failedToLaunch`), `ProcessRunState`, `ProcessRequest`, `ProcessEvent`, `ProcessOutput`, `LineStreamDecoder` (handles split multi-byte UTF-8, CRLF, partial final lines, invalid UTF-8 with U+FFFD), `ProcessRun`, `ProcessRunner`, and `WorkspaceProcessTracker`. Launches executables directly via `posix_spawn` with `POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT`, `posix_spawnattr_setpgroup(&attr, 0)`, and `posix_spawn_file_actions_addchdir` (macOS 26 replacement for `_np`), connecting stdin to `/dev/null` unless input is supplied (using `F_SETNOSIGPIPE` on stdin pipes). Streams stdout/stderr on a serial queue with non-blocking `DispatchSource.makeReadSource` and delivers ordered lines to `@MainActor` via `DispatchQueue.main.async` before `.finished`. Cancellation sends `SIGTERM` to `-pgid` and escalates to `SIGKILL` after `terminationGracePeriod`, keeping the grace timer armed if `kill(-pgid, 0)` still reports surviving children after the parent is reaped. `WorkspaceProcessTracker` tracks per-window runs and ignores late exits from superseded runs in a slot.
- `Sources/EditorCore/ShellEnvironment.swift`: `ShellEnvironment.capture` strips transient `PWD`, `OLDPWD`, `SHLVL` and `_` (and `ProcessRunner.validateAndSpawn` sets `PWD` to `workingDirectory` unless overridden in `environmentAdditions`), runs `<shell> -l -i -c` with `/dev/null` stdin and unique start/end sentinel markers around `/usr/bin/env -0` (5 s timeout), stripping startup banners/MOTDs and falling back to inherited env + common bin directories (`~/.local/bin`, `/opt/homebrew/bin`, `/opt/homebrew/sbin`, `/usr/local/bin`, system dirs) on timeout or failure. `applyingPathOverride` expands `~`, prepends entries ahead of captured `PATH` (or expands `$PATH`/`${PATH}` in place) and deduplicates. `ToolResolver` resolves `git`, `gh`, `claude` and `codex` and probes `--version` concurrently.
- `Sources/Pre/AppEnvironmentStore.swift`, `Sources/Pre/SettingsView.swift`, `Sources/Pre/PreApp.swift`, `Sources/Pre/UnsavedChangesUI.swift`, `Sources/Pre/WorkspaceWindow.swift`: captures login-shell environment once on launch (`PreAppDelegate.applicationDidFinishLaunching`), exposes a native SwiftUI `Settings` scene (`⌘,`) with capture status, editable `PATH Override` (`PrePathOverride` in `UserDefaults`), effective `PATH`, and live `git`/`gh`/`claude`/`codex` version & path rows; wires per-window `WorkspaceWindowModel.processes` (`startProcess` defaulting to `mainFolder`, cancelled on window close and app termination).
- `.agents/skills/process-runner/SKILL.md`: folded in sentinel markers, `/dev/null` stdin, `posix_spawn_file_actions_addchdir`, `POSIX_SPAWN_CLOEXEC_DEFAULT`, serial-queue reaping/cancellation, and `DispatchQueue.main.async` FIFO ordering.
- Review hardening: `ProcessRunController` retains itself (`selfRetain`) until `finishLocked` completes so discarded `ProcessRun` handles still deliver callbacks and reap children; `ShellEnvironment.resolveExecutable` resolves relative executables and relative `PATH` entries against `request.workingDirectory` (validated before resolution); `cancel()` resets `groupConfirmedDead = false` when signalling a live group after leader exit so pipe EOF cannot disarm `SIGKILL`; `PreAppDelegate.applicationShouldTerminate` returns `.terminateLater` and waits up to 5 s via an unstructured deadline-raced `ProcessRunner.cancelAndWait` (using `BoundedWaitGate` so a stuck `run.wait()` cannot block past the deadline; on timeout it resets `isCancellingForQuit` and presents a **Keep Waiting** / **Quit Anyway** warning alert) across `WorkspaceRegistry.shared.allActiveRuns` (which combines open windows, `drainingRuns` handed off by recently closed windows via `drainActiveRuns()`, and `ProcessRunner.shared.activeRuns` covering login-shell capture and CLI version probes, after `AppEnvironmentStore.shared.cancelPendingProbes()`); `WorkspaceWindowModel.startProcess` uses `ProcessRunner.start(_:environmentProvider:onEvent:)` and `runProcess` uses `ProcessRunner.startBuffered` registered in `processes` for its full lifetime so both await `AppEnvironmentStore.shared.environment()` and stay visible to window close and app quit.
- `Tests/EditorCoreTests/ProcessRunnerTests.swift` and `Tests/EditorCoreTests/ShellEnvironmentTests.swift`: 22 new tests covering `LineStreamDecoder`, spaced directories, stdout/stderr streaming, partial tails, invalid UTF-8, verbatim arguments, closed/explicit stdin, non-zero exit, missing executable, discarded handles, relative executables and `PATH`, cancelling a parent + `SIGTERM`-ignoring child (including early leader exit with pipe-closing child), `WorkspaceProcessTracker` late-exit protection and `cancelAllAndWait`, deferred `environmentProvider`, noisy login-shell capture, timeout fallback, `PATH` override lookup order, executable resolution, and `ToolResolver`.

**Verification**
- `swift build` and `scripts/build-app.sh`: succeeded cleanly (zero warnings in new files), signed `build/Pre.app` with `Pre Local Signing`.
- `scripts/test.sh`: 177 tests in 19 suites passed in 0.82 s, covering discarded `ProcessRun` handles, relative executables (`./sh` in `/bin`, `./scripts/test.sh`) and relative `PATH` entries, cancelling a parent + `SIGTERM`-trapping child in a spaced folder, cancelling after early leader exit when a descendant closes pipes on `SIGTERM`, `WorkspaceProcessTracker.cancelAllAndWait`, deferred async `environmentProvider` + pre-launch cancellation, noisy login-shell capture, and timeout fallback.
- Finder launch check: opened `build/Pre.app` via `tell application "Finder" to open POSIX file ...`, verified inherited `PATH=/usr/bin:/bin:/usr/sbin:/sbin` (`ps eww`), pressed `⌘,` to open `Pre Settings`, and confirmed via System Events + cropped capture (`build/screenshots/settings-final.png`) that login-shell capture succeeded (`Captured from /bin/zsh`) and resolved all four CLIs with zero filesystem permission prompts:
  - `git`: `git version 2.54.0 (Apple Git-157)` at `/usr/bin/git`
  - `gh`: `gh version 2.103.3 (2026-10-26)` at `/opt/homebrew/bin/gh`
  - `claude`: `2.1.329 (Claude Code)` at `/Users/ccui/.local/bin/claude`
  - `codex`: `codex-cli 0.171.0` at `/Users/ccui/.local/bin/codex`
- Live deferred-quit check in `build/Pre.app`: launched with `open -n --env SHELL=/tmp/pre-slow-shell.sh build/Pre.app` (a fixture shell spawning a `SIGTERM`-ignoring child), verified `Pre`, shell and child were alive, sent `tell application "Pre" to quit`, and confirmed quit waited ~804 ms through the 500 ms `SIGTERM` → `SIGKILL` escalation and exited with all three processes dead.
- Live `PATH Override` check in `Pre Settings`: pointed `PATH Override` at `/tmp/pre-override-bin` containing a fixture `codex` script and confirmed Settings updated `Effective PATH` and resolved `codex` to `codex-override 9.9.9` at `/tmp/pre-override-bin/codex`; cleared `PrePathOverride` and removed `/tmp/pre-override-bin` afterward.

**Needs human check**
- Check `Pre Settings` (`⌘,`) in light mode, and confirm double-clicking `Pre.app` from Finder shows no unexpected permission prompts.

**Note**
- **Lookup order**: Settings `PATH Override` entries (colon-separated, `~` expanded; prepended ahead of captured `PATH`, or substituting `$PATH`/`${PATH}` if present) → captured login-shell `PATH` (from `$SHELL` / `getpwuid` / `/bin/zsh` `-l -i -c`, or fallback `~/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin` + inherited `PATH` + `/usr/bin:/bin:/usr/sbin:/sbin`), deduplicated preserving first occurrence.
- **Cancellation behavior**: `SIGTERM` to `-pgid`, escalating to `SIGKILL` to `-pgid` after `terminationGracePeriod` (default 2 s; 0.5 s for shell/tool probes), waiting until both parent is reaped and `kill(-pgid, 0)` returns `ESRCH` (with a 250 ms post-group-death pipe drain guard in case an escaped `setsid` grandchild holds stdout/stderr open).
- **Permission prompts**: None observed when launching from Finder and probing `/bin/zsh`, `git`, `gh`, `claude` and `codex`.
- Not committed (commit only when asked).

**Next** — Begin PLAN.md step 5b (Custom languages and themes) as in Current state (or step 6 Read-only Git if preferred).

## Step 5 review · 2026-11-22

**Request** — Review last commit, `29d0bed`.

**Verification** — `scripts/test.sh` passed all 167 tests. A standalone Swift probe compiled with ProcessRunner.swift and ShellEnvironment.swift discarded the handle from startRaw for /bin/sleep 0.1 and observed no completion callback within one second. Running ./sh with /bin as the request directory returned failedToLaunch. Inspection also found premature completion during cancellation after leader exit, asynchronous cancellation during app termination, and early workspace launches using the fallback environment.

**Next** — When addressing the review, first add a regression test confirming that a discarded run handle still delivers completion.

## Step 3 · Disk sync (3a encodings and line endings, 3b workspace watcher, 3c external changes to open buffers) · 2026-11-22

**Request** — "check progress and proceed": Next in Current state was Step 3.

**Changed**
- 3a · `Sources/EditorCore/TextFile.swift` (replaces the UTF-8-only `TextFile` in `UnsavedChanges.swift`): `TextFormat` (encoding, byte order mark, line ending) and `DiskText` (text, format, `DiskDigest` = SHA-256 of the exact bytes). Detects UTF-8 (with or without BOM), UTF-16 LE/BE and UTF-32 LE/BE by BOM, and BOM-less UTF-16 by its zero bytes. Files with one kind of line ending (LF, CRLF, CR) are edited with `\n` and converted back on save, including lines pasted with other endings; files that mix them are edited and saved verbatim. `decode` refuses anything that wouldn't re-encode to the same bytes (Latin-1, binary, unpaired surrogates), so a save never silently rewrites a file. `FileBuffer` keeps `format` and `knownDigest` (the disk revision it last read or wrote).
- 3b · `Sources/EditorCore/DiskChanges.swift`: `FolderWatcher` (FSEvents, file-level events with extended data, 100 ms latency, delivered on the main queue, paths mapped back to the folder's own spelling via `realpath`) and `DiskChanges` (changed paths, folders to re-list, rescans, and renames paired by file ID: of two renamed events with one ID, the missing path is the source). `FileOutline.refresh(_:)` re-lists loaded folders, keeps renamed folders expanded and forgets gone ones. `MainAreaState.rename(entry:to:)` (layout leaves, location memory and fallbacks, popup) and `RecentFiles.replace(_:with:)`. `WorkspaceWindowModel` watches the main and reference folders (restarted when they change), refreshes explorers, follows renames (entry, view, memory, selection, buffer with its edits and undo via `FileBuffer.moved(to:)`), and drops recent entries whose file is gone unless they are showing or have unsaved edits.
- 3c · `Sources/EditorCore/DiskSync.swift`: `reconcile` (unchanged / adopt / reload / conflict / deleted / unreadable), `change(from:to:)` (smallest single UTF-16 replacement, never splitting a surrogate pair), recovery naming in `~/Library/Application Support/Pre/Recovered/<name> (disk version YYYY-MM-DD at HH-mm-ss).<ext>`. `FileBuffer` is now an `ObservableObject` with `diskState`: a clean buffer reloads silently as one undoable edit of only the changed range (selection and scroll elsewhere survive); a dirty buffer shows a banner (`FileEditor`/`DiskBanner` in `MainArea.swift`) with **Use Disk Version** (undoable: ⌘Z brings the edits back) and **Keep Mine** (copies the disk version to Recovered first); every save first copies a disk version the buffer hasn't seen to Recovered; a deleted file that is showing or dirty counts as unsaved and offers **Save** (recreates) and **Close** (`WorkspaceWindowModel.discardDeletedFile`); after a copy, the banner names it with **Show in Finder**.
- Tests: `TextFileTests`, `DiskChangesTests` (including a live FSEvents test in a temp folder with a space), `DiskSyncTests`.

**Verification**
- `scripts/test.sh` — 138 tests in 17 suites passed, three runs in a row.
- `scripts/build-app.sh`, then in `build/Pre.app` with `/tmp/pre sync` (opened with ⌘O, ⇧⌘G):
  - 3a: `crlf.txt` (`one\r\ntwo\r\n`) shows two clean lines; typing a line and ⌘S writes `three\r\n`; undoing back and saving gives bytes identical to the original (`cmp`). Same for `utf16.txt` (`FF FE`, UTF-16 LE, CRLF): the new line was saved as UTF-16 LE CRLF, and the undo-and-save round trip was identical.
  - 3b: `mv utf16.txt wide.txt` renamed the showing entry in the sidebar and view title; `rm crlf.txt` removed its non-showing sidebar entry; `touch new.swift`, `mkdir "src dir"`, `rm utf16.orig` updated the explorer live; inside the expanded `src dir`, a new `inner.swift` appeared and `mv "src dir" lib` kept it expanded under the new name.
  - 3c: rewriting `clean.txt` from the shell reloaded the clean buffer silently with the caret kept at the end; with unsaved edits, a second rewrite showed the conflict banner; Use Disk Version showed the disk text (clean), and ⌘Z restored the edits (dirty); Keep Mine copied `agent v4` to Recovered before any save, leaving the file and the edits alone, and the following ⌘S wrote the edits without a second copy; ⌘S during a conflict (without choosing) also copied the disk version first; `rm clean.txt` while showing gave the deleted banner with the unsaved dot, Save recreated it, and after another `rm`, Close removed the view and entry.

**Needs human check**
- Real agent or Git workflows (`git checkout` of many files, an agent's atomic temp-and-rename writes) against open buffers: expect silent reloads for clean buffers and a single banner for dirty ones.
- Banner look in light mode and in narrow popups (checked only in dark mode, full width).

**Note**
- Supported encodings: UTF-8 (±BOM), UTF-16 LE/BE (±BOM; BOM-less only when mostly ASCII), UTF-32 LE/BE (BOM). Anything else opens as "isn't text in UTF-8, UTF-16 or UTF-32".
- How integrations report a disk change: nothing to call. Every writer (agents, tasks, Git) goes through the filesystem and the window's `FolderWatcher` → `WorkspaceWindowModel.diskChanged(_:)`. Code inside Pre that writes a file another buffer holds can call `diskChanged([DiskEvent(url:)])` to skip the 100 ms latency.
- `resolvingSymlinksInPath` strips `/private`, so it can't match FSEvents paths; use `realpath`.
- Renames are paired only within one FSEvents batch; a rename split across batches looks like delete plus create (the open buffer then shows the deleted banner instead of following).
- Recovered copies are never cleaned up automatically. There is no compare view yet (diffs come with step 7).
- Not committed (commit only when asked).

**Next** — Step 4: Highlighting (`PLAN.md`). Add incremental syntax coloring for Swift plus one or two common languages (say JSON and Markdown) with system-appearance colors, applied as temporary or storage attributes in `FileBuffer` without replacing the string, moving the selection, breaking marked text or adding undo entries (disk-sync reloads in `FileBuffer.reload` use the editor attributes in `NSTextStorage.editorAttributes`, so re-highlight the changed range after them). It works when `scripts/test.sh` covers the tokenizer in `EditorCore`, and in `build/Pre.app` typing in a Swift file recolors as you type, stays responsive in a 50k-line file, and switching light/dark updates the colors.

## Step 2 follow-up · Projects popup snap at the end of opening (2026-11-22)

**Request** — Opening the project folder popup showed a small mismatch between the last animation frame and the settled popup.

**Changed** — `Sources/Pre/PopupLayer.swift`: `EntryCard` clamps the content scale to 1 and centers the content while the card is larger than its full size (spring overshoot). `Sources/Pre/MainAreaTree.swift`: each card is wrapped in `PopupMotion` (`Animatable` over `fraction` and `paneFraction`), so a release or button animation lays the popup out per frame from the interpolated values instead of letting SwiftUI interpolate only the rendered frame and scale. Native-editor skill notes the cause and the frame-recording technique.

**Verification** — `scripts/build-app.sh`, opened this repo folder, right-swiped the `pre` row (`swift scripts/swipe.swift 55 62 120 0 6`) while recording with `screencapture -v`, and diffed extracted frames. Before: after the overshoot, ~35–40k pixels (list rows only; card edges and header identical) stayed wrong for ~8 frames, then snapped (also at `-PreAnimationScale 8`). After: during the overshoot only the card border moves (≤12k px at 8× slow motion) and it settles into the final frame without a jump; the same holds when swiping past the open point (`320 0 20 --no-end`, then `end`). `scripts/test.sh`: 138 tests passed.

**Needs human check** — Open the Projects popup with a real trackpad, both a gentle swipe and a fling past the open point; the list should not jump when the popup comes to rest, and the overshoot should still feel like a bounce.

**Note** — Don't scale AppKit-backed content (List/NSTableView, text views) above 1 in a card transform; see the native-editor skill.

**Next** — Step 4: Highlighting (`PLAN.md`), as in Current state.

## Step 2 follow-up · No overshoot when a popup lands open (2026-11-22)

**Request** — An unexpected overshoot showed when the popup finished opening; find its source, then (human's decision) remove it.

**Changed** — The source was `Motion.release` (`Sources/Pre/SwipeController.swift`): `.interpolatingSpring(duration: 0.3, bounce: 0.1)` starting at the fingers' speed. Measured at `-PreAnimationScale 8` on a fast release (`swipe.swift 55 62 160 0 4`), the card's right edge peaked about 8 pt past its final position before the previous fix and about 5 pt after it (the content now stays still, so only the card edge moved). `Motion.release` takes a `bounce` parameter (default 0.1, unchanged elsewhere); the opening release and the spring back to open after a partial dismiss pass 0. With bounce 0 a fast release still overshot about 4.5 pt, because a critically damped spring passes its target when it starts faster than 2π / duration, so the velocity is capped there when bounce is 0. The finger-driven stretch past the open point (`SwipeTracker.overshoot = 0.04`) is unchanged.

**Verification** — Edge positions per recorded frame (2× pixels, final right edge 1636): fast release 1112 → … → 1636 and slower release 1403 → … → 1636, both increasing steadily with no value past the final one. `scripts/test.sh`: 138 tests passed.

**Needs human check** — On a real trackpad, a quick flick that opens a popup should land without a bounce and still feel quick; a slow swipe should feel unchanged.

**Next** — Step 4: Highlighting (`PLAN.md`), as in Current state.

## Step 2 follow-up · No overshoot animations (2026-11-22)

**Request** — Disable overshoot animation.

**Changed** — `Sources/Pre/SwipeController.swift`: `Motion.spring` bounce 0.12 → 0; `Motion.release` always uses bounce 0 (the `bounce` parameter from the previous entry is removed) with the initial velocity capped at 2π / duration. `Sources/EditorCore/SwipeTracker.swift`: removed `Configuration.overshoot`; `transformFraction` stops at 1 (test renamed `transformFollowsTravelThenStops`, expects 1 far past the open point). `Sources/Pre/SidebarToggleButton.swift`: `.snappy` → `.smooth`. The content scale clamp in `EntryCard` stays as a guard.

**Verification** — `scripts/test.sh`: 138 tests passed. In `build/Pre.app` with this repo folder: a right swipe held 400 pt past the open point (`swipe.swift 55 62 400 0 25 --no-end`) and the same popup after `end` are pixel-identical (`imgdiff` 0 px). A fast release at `-PreAnimationScale 8` (`160 0 4`): card right edge 1471 → 1580 → 1616 → 1629 → 1634 → 1635 → 1636, never past its final position.

**Needs human check** — On a real trackpad: opening, dismissing and expanding popups, left-swipe row spring-back and the sidebar toggle should all settle without a bounce and still feel responsive.

**Next** — Step 4: Highlighting (`PLAN.md`), as in Current state.


## Step 4 · Syntax highlighting (2026-11-22)

**Request** — Proceed from step 3 to incremental highlighting.

**Changed** — EditorCore’s SyntaxLanguage returns UTF-16 token ranges for Swift and JSON. FileBuffer’s TextKit layout manager colors the lines being painted with dynamic AppKit temporary foreground attributes. Edits, disk reloads and extension changes invalidate its cached range.

**Verification** — `swift build`, `scripts/test.sh` (140 tests passed), and `scripts/build-app.sh` succeeded. In the signed bundle, opened /tmp/PreSyntaxDemo/Large.swift (50,000 lines), typed and saved “var demo = 123” at the start. Captures showed a purple keyword and blue number in both appearances. Replacing the first line externally produced a red string on reload. At the start of that line, typing “// probe ” and saving reached disk in 0.28 s including automation. One ⌘Z and save restored the original line in 0.33 s.

**Needs human check** — Compose and commit marked text with a preferred input method and check the candidate window and selection.

**Note** — Coloring is line-oriented. Multi-line comments, raw strings and multi-line literals lack cross-line parsing. The appearance check restored dark mode.

**Next** — Begin PLAN.md step 5 from DESIGN.md §5 and the existing title-bar input. Implement the first deterministic file match so typing a filename and choosing the result opens that file in the signed app.

## Step 4 follow-up · Highlighting extensibility review

**Request** — Commit step 4 and review the plan for adding built-in and custom languages.

**Verification** — Committed the verified step as `cde065b`. Reviewed PLAN.md step 4 against SyntaxLanguage.swift and FileBuffer.swift. The renderer consumes token kinds and UTF-16 ranges. Language selection and lexical rules are compiled into the app. The plan defines neither a custom definition format nor a way to load one.

**Note** — A proposed acceptance check is to install a definition for a new extension, open and edit a sample, and see its tokens colored without rebuilding Pre. This review did not change the roadmap.

**Needs human check** — None for the plan review.

**Next** — Continue with the step 5 instruction in Current state unless the human prioritizes custom language definitions.

## Process · Faster agent sessions (2026-11-22)

**Request** — Agents were getting slower; find the cause and fix it.

**Changed** — Measured first: `swift build` 7.5 s, `scripts/test.sh` 8 s (140 tests), `scripts/build-app.sh` 13 s, about 8,400 lines of Swift, so neither build, tests nor code size is the cause. The three largest session transcripts (18–44 MB) held 189, 92 and 50 screenshots against 2, 0 and 10 edits, and every session started from a 232 KB HANDOFF.md (14 KB Current state) and a 35 KB native-editor skill. Fixes: `scripts/capture-window.sh` takes an optional `x,y,w,h` crop in window points; the native-editor skill is a 5 KB core with a verification budget (numbers before pictures, cropped captures read once, hand off after three visual rounds) plus six files in `.agents/skills/native-editor/references/`, every old line kept; HANDOFF.md entries through step 2e and the old Current state moved to `docs/archive/HANDOFF.md`, and Current state rewritten at about 3 KB; AGENTS.md (CLAUDE.md links to it) gained the budget and handoff size rules.

**Verification** — `scripts/capture-window.sh build/screenshots/crop-test.png 0,0,260,200` on the minimal fixture gave a 520×400 image of the traffic lights and the Home and Changes rows, aligned with the window's top-left corner. A script confirmed every non-heading line of the old skill landed in one of the new files.

**Needs human check** — Whether the next sessions actually run faster.

**Next** — Begin PLAN.md step 5 as in Current state.

## Process · Archive folder and doc cleanup (2026-11-22)

**Request** — Create a separate folder for archived markdown and clean up PLAN.md, HANDOFF.md and DESIGN.md where it makes sense.

**Changed** — New `docs/archive/`: `HANDOFF.md` (the old log, moved from `HANDOFF-archive.md`), `PLAN-completed-steps.md` (original rows for steps 1–4) and `DESIGN-history.md` (version notes, superseded passages, the version 1 review summary). PLAN.md: steps 1–4 collapsed into a short Done list, deployment target and testability lines updated (AFM3 variant is system-chosen; scripts can drive the app). DESIGN.md: version history reduced to one line, the 3B/20B proposal replaced by the decided rule (system picks the variant, macOS 26 target), the swipe row-appearance bullet and input-box icon rationale trimmed to design altitude, the answered model-size open question removed and the rest renumbered, terminal scope pointed at step 14, and "Review of version 1" became "Guidance from the version 1 review" keeping its three subsections. AGENTS.md and Current state point at `docs/archive/`.

**Verification** — `grep` finds no remaining `HANDOFF-archive` references and no 3B/20B mentions in PLAN.md or DESIGN.md; the cross-reference to the review section was updated. No code changed.

**Needs human check** — Skim DESIGN.md to confirm the trimmed passages match your intent.

**Next** — Begin PLAN.md step 5 as in Current state.

## Plan · Reorder steps (Worktrees before polish, intelligence after polish) · 2026-11-22

**Request** — Move Worktrees (old step 17) before End-to-end polish (step 16), and move Unified input box and interface intelligence (old step 5) after End-to-end polish.

**Changed** — `PLAN.md`: reordered and renumbered remaining steps 5–17 so 5 is Process runner, 6 Git status and diffs, 7 Git actions, 8 Agent spike and chat smart entries, 9 Claude adapter, 10 Codex adapter, 11 Change review, 12 GitHub, 13 Terminal smart entries and archive, 14 Tasks and running-build entries, 15 Worktrees (dropped "(lower priority)"), 16 End-to-end polish, and 17 Unified input box and interface intelligence. Updated cross-step references (steps 9/10, unified input box / curated ranking hooks in steps 7, 8, 11, 13, 14, and model on/off walkthrough in steps 16–17). Updated step references in `DESIGN.md` (terminal scope step 13; Worktrees status), `.agents/skills/native-editor/SKILL.md` (step 17), `.agents/skills/interface-intelligence/SKILL.md` (step 17), and `HANDOFF.md` Current state.

**Verification** — `git diff` and `grep` confirm consistent step numbering 5–17 across `PLAN.md`, `DESIGN.md`, `HANDOFF.md` Current state, and `.agents/skills/`. No code changed.

**Needs human check** — Confirm the adjusted wording on steps 15–17 matches your intent.

**Note** — Steps 7, 8, 11, 13 and 14 no longer depend on the unified input box popover or curated sidebar ranking existing first; those integrations and the on-device model on/off walkthrough are carried into step 17.

**Next** — Begin PLAN.md step 5 (Process runner) as in Current state.

## Step 4b · Highlighting for popular languages (2026-11-22)

**Request** — Before step 5, implement syntax highlighting for all the popular languages. Custom highlighting can come later.

**Changed**
- `Sources/EditorCore/SyntaxLanguage.swift`: `SyntaxLanguage` is now a struct (id, name, extensions, file names, fence aliases, `#!` interpreters, grammar) with `all`, `named(_:)` and `forFile(named:firstLine:)`. Kinds gained `type`, `attribute`, `inserted` and `deleted`.
- `Sources/EditorCore/SyntaxScanner.swift`: `CodeRules` is a line scanner driven by data: line and block comments (optionally nested or line-start only), strings (multi-line, raw, char literals, not after a value), numbers, keywords, built-ins, capitalized types, prefix attributes (`@x`, `#if`, `$HOME`, `:sym`), Rust `name!` macros, and keys and sections for config files. `Markup` (HTML/XML: tags, attributes, values, comments, CDATA, entities, `<script>`/`<style>` colored as JavaScript/CSS), `Markdown` (headings, lists, quotes, rules, code spans, links, fenced code in its own language) and `Diff`. `ScanState` carries open comments, strings, fences and tags to the next line.
- `Sources/EditorCore/SyntaxCatalog.swift`: 49 languages: Swift, Objective-C, Objective-C++ (also `.h`), C, C++, C#, Java, Kotlin, Scala, Groovy/Gradle, Go, Rust, Zig, Dart, Python, Ruby, PHP, Perl, Lua, R, Julia, Elixir, Haskell, Clojure, JavaScript, TypeScript, Shell (bash/zsh/sh and dotfiles), Fish, PowerShell, SQL, HTML (also Vue/Svelte/Astro), XML (plist, svg, xib, storyboard…), CSS, SCSS/Sass/Less, JSON(C), YAML, TOML, INI/properties/gitconfig, .env, Markdown, Dockerfile, Makefile, CMake, Diff/patch, GraphQL, Protocol Buffers, Terraform/HCL, LaTeX, ignore files.
- `Sources/EditorCore/SyntaxHighlighter.swift`: colors any range on demand, with scanner-state checkpoints every 16K characters that an edit truncates. Lines over 20K characters are colored only near what is drawn.
- `Sources/Pre/FileBuffer.swift`: `SyntaxLayoutManager` uses the highlighter, tracks colored characters in an `IndexSet`, and after an edit forgets everything below it and redraws the visible rect. Language comes from the file name or a `#!` line. Colors: teal for types and keys, orange for attributes, green and red for diff lines.
- Native-editor skill: highlighting section in `references/text-saving-disk.md`; driving notes (frontmost, AX focus, `open --stderr`) in `references/driving-and-capture.md`.

**Verification**
- `scripts/test.sh`: 150 tests passed. New tests cover detection (extensions, file names, `Dockerfile.dev`, `.env.local`, shebangs with `env -S` and version suffixes), every language scanning a hostile sample with ordered in-bounds tokens, multi-line and nested comments and strings, family details (Rust lifetimes versus char literals, shell `#` mid-word, SQL `''`, YAML/TOML keys, Swift attributes, Ruby symbols, Haskell primes, Lua long comments), HTML with script embedding, Markdown with a Swift fence, diff, checkpoints surviving and truncating on edits, long lines, and a 2 MB scan (0.26 s in a debug build).
- `scripts/build-app.sh`, then in `build/Pre.app` with `/tmp/PreSyntaxDemo`: `a.py` (decorator, docstring spanning lines, comment, built-ins), `b.html` (multi-line comment, attributes, `&copy;` (checked by pixel: `#f4a759`), JavaScript in `<script>`, CSS in `<style>`), `c.md` (heading, code span, link, list, quote, Rust fence colored as Rust), `d.rs` (nested comment, lifetimes plain, `'y'` string, `println!`), `e.yaml` (keys, `yes`) and an extensionless `run` with `#!/usr/bin/env bash` all colored as expected. Typing `"""` at the top of `a.py` recolored every line below, and ⌘Z restored it. In a 50,000-line Swift file (timed with temporary logging): `/*` at the top grays the whole file (nested comments), ⌘↓ then rescanned 2.15 MB in 14.4 ms, each highlight while typing took ≤0.1 ms, and ⌘S reached disk in 0.21 s. In light mode, the commented file showed gray, and the system restored dark mode afterward.

**Needs human check**
- Color choices on real projects in both appearances (teal and orange are new).

**Note**
- Coloring stays display-only (temporary attributes); selection, marked text and undo are untouched, as in step 4.
- `.h` opens as Objective-C++ so C, C++ and Objective-C headers all get their keywords.
- Known gaps: heredocs, regex literals, interpolation, Rust `#[...]`, Markdown emphasis, PHP inside HTML, embedding deeper than one level. The language doesn't change when a `#!` line is typed into an open file without an extension; reopen it.

**Next** — Begin PLAN.md step 5 as in Current state.

## Process · Docs, skills and capture script cleanup (2026-11-22)

**Request** — Review the trimmed markdown files and skills for issues, then clean them all up.

**Changed**
- `.agents/skills/native-editor/SKILL.md`: added the `.fill` SF Symbol rule for view-capable entry kinds and updated the `text-saving-disk.md` reference blurb to include highlighting.
- `.agents/skills/native-editor/references/`: added `PreKeepDotPreOutOfGit` to `windows-and-explorer.md` (and `.agents/skills/source-control/SKILL.md`); updated `text-saving-disk.md` heading for step 4; resolved contradictions and stale notes in `driving-and-capture.md` (capture crop docs, 32 pt held swipe) and `toolchain-and-titlebar.md` (sidebar divider); consolidated and tightened `sidebar-swipes-popups.md` (10.5 KB → 7.9 KB) and moved the active 140 ms gray popup-row highlight rule there from `docs/archive/DESIGN-history.md` (`## Superseded`).
- `scripts/capture-window.sh`: switched cropped captures from screen-coordinate `screencapture -R` to window-targeted `screencapture -o -x -l` plus CoreGraphics cropping, so occluded windows still capture Pre and float point regions work.
- `PLAN.md` and `DESIGN.md`: replaced remaining bare `swift test` mentions with `scripts/test.sh` and updated Non-goals to "after step 17".
- `HANDOFF.md`: restored Current state **Next** to step 5 (Process runner), which the step 4b edit had reverted to the pre-reorder step 5.

**Verification** — Ran `scripts/capture-window.sh` on `build/Pre.app` (`-PreSidebarFixture minimal`) uncropped (`2200×1772`), integer crop `0,0,260,200` (`520×400`), and float crop `12.5,40.5,200.5,120.5` (`401×241`); both crops had `0` differing pixels against the corresponding slice of the uncropped capture. Audited active docs/skills for remaining `swift test` references (only the "not bare `swift test`" warnings in `AGENTS.md` and `toolchain-and-titlebar.md`). No app code changed.

**Needs human check** — None.

**Next** — Begin PLAN.md step 5 (Process runner) as in Current state.

## Step 2 follow-up · Record the zoom-in design rule · 2026-11-23

**Request / changes** — Committed the verified sidebar-to-pane zoom (`f180aaa`), then documented a preference, not a requirement, for Core Animation on UI zoom-ins in `DESIGN.md` §Interaction. The design note is separate from the implementation commit.

**Verification** — `git commit` reported eight files committed on `main`. The subsequent change is documentation only; no new runtime checks were needed.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Zoom from sidebar to main view · 2026-11-23

**Request / changes** — Use Core Animation for the direct sidebar-to-view zoom. `SwipeController` captures the mounted row on sidebar open or selection; `MainAreaTree` supplies the final split rectangle to the shared opener in `PopupLayer.swift`. The docked pane takes over on settle or input. Existing panes are focused without replay; Reduce Motion skips the zoom.

**Verification** — `scripts/build-app.sh` built and signed `build/Pre.app`. With `-PreSidebarFixture minimal -PreSwipeDebug YES -PreAnimationScale 5`, `swift scripts/pointer.swift click 62 90` opened Changes; the CA log recorded `(16,84,197.5,20)` → `(239.5,46,850.5,664)`. Right-click Home (`62 62`) → Open to the Right produced a distinct CA target `(669.75,46,420.25,664)`; System Events read both Changes and Home after handoff.

**Needs human check** — Normal-speed motion and perceived continuity when opening a file into a pane.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Confirm hiding a persistent entry by swipe · 2026-11-23

**Human request** — Swiping left on a persistent entry should confirm like an unsaved file does, with a button named Hide.

**Changes** — `SidebarSwipeActions` (`Sources/EditorCore/SidebarClose.swift`) decides what a committed left swipe reveals: `.saveOrDiscard` for unsaved files, `.confirm("Hide")` for persistent entries, `.confirm("Remove")` for reference folders, nil (close at once) otherwise. `SwipeController` replaces `needsCloseConfirmation` with `swipeActions`, sizes the reveal per kind (`SwipeActionMetrics.revealWidth(_:)`), remembers `revealedActions`, and adds `performConfirmRevealedClose` (same close path and ⌘Z undo as before). `SidebarEntryRow` renders one 50 pt `Hide` (64 pt `Remove`) button. Follow-up: all swipe buttons (Save, Discard, Hide) restyled as neutral gray 6 pt rounded rectangles with primary text, like Calendar's Decline / Maybe / Accept; capture `build/screenshots/hide-calendar.png` confirmed the Hide look. Recent files still close immediately.

**Verification** — `scripts/test.sh`: 188 tests passed (new `leftSwipeAsksBeforeHidingPersistentEntriesAndDiscardingEdits`). In `build/Pre.app -PreSidebarFixture minimal`: `swift scripts/swipe.swift 62 90 -120 0 12` on Changes → cropped capture shows the row latched with a red Hide button; AX press on the `Hide` button → Changes row gone, Edit menu reads "Undo Hide Changes"; ⌘Z → Changes back; swipe again then `swipe.swift 62 90 80 0 8` (right) → Hide button gone, row stays. Untested in app: the Remove label on a reference folder, and Save/Discard on a dirty file after the refactor (same code path, now keyed on `.saveOrDiscard`).

**Needs human check** — Trackpad feel of the Hide reveal.

**Next** — Unchanged: Step 7 hunk staging (see Current state).

## Step 7a · Stage and unstage files in Changes · 2026-11-23

**Request** — "take over the current implementation of next step": finish and verify the in-progress staging work from the previous session.

**Changed**
- `Sources/EditorCore/GitIndexCommand.swift`: arguments for staging (`add --all --`) and unstaging (`restore --staged --`, or `rm --cached -r` before the first commit), including both paths of a rename. Tests in `Tests/EditorCoreTests/GitIndexCommandTests.swift` run real Git on temp repos (partial staging, rename, deletion, untracked, dash and space paths, no HEAD).
- `Sources/Pre/GitWorkspace.swift`: `runGitAction` (takes the index lock, no `GIT_OPTIONAL_LOCKS`, refreshes status through `runProcess`), `stage`/`unstage`, `GitWorkspace.changes(in:)`. In `GitContent`, each row has a ⊕/⊖ button and a context-menu item. Each group header has Stage All / Unstage All / Mark All Resolved (Conflicts stage via `git add`). A failed action shows Git's stderr in red with Dismiss (`WorkspaceWindowModel.gitActionError` in `WorkspaceWindow.swift`).

**Verification**
- `swift build` clean. `scripts/test.sh`: 187 tests in 21 suites passed.
- `build/Pre.app` with `/tmp/pre stage` (`-dual.txt` `MM`, untracked `--` and `untracked.txt`), clicks via `scripts/pointer.swift`, checked with `git status --porcelain`: ⊖ on staged `-dual.txt` → ` M` (worktree `a b c` intact) and the Staged section disappeared. Untracked Stage All → `A  --`, `A  untracked.txt`. ⊖ on `--` → `?? --`. ⊕ on `-dual.txt` → `M `. With a stale `.git/index.lock`, ⊕ showed "fatal: Unable to create '…/index.lock': File exists. Another git process…" inline, the list stayed usable, and Dismiss cleared it. An open Staged diff for `-dual.txt` went from the `+b +c` hunk to "No differences." after unstaging.

**Needs human check**
- How the row buttons and header buttons look (placement, light mode), and whether clicks near them feel right in the List.

**Note**
- SwiftUI List rows in Changes don't expose button labels to System Events `entire contents`. Drive them by position (the buttons sit at the row's right edge, about x = window width − 34).
- The Staged diff refresh was checked with an unstage from the shell because Changes was behind the diff view. In-app actions take the same `refreshGit` → `gitRevision` path.
- Hunk staging is not done yet.
- Not committed.

**Next** — Hunk staging, as in Current state.

## Step 2 follow-up · Soften sidebar click-to-pane motion · 2026-11-23

**Request / changes** — Keep Core Animation for opening panes but restore the earlier subtle movement. `MainAreaTree.swift` uses a centered starting rectangle at the original 94% insertion scale. `SwipeController.swift` supplies the bounce-free layout spring (0.2 s parameter), not the popup spring. Popup gesture geometry and Reduce Motion handling are unchanged.

**Verification** — `scripts/build-app.sh`; `open -n build/Pre.app --args -PreSidebarFixture minimal -PreSwipeDebug YES`; `swift scripts/pointer.swift click 62 90`. The CA log showed 799.47 × 624.16 → 850.5 × 664 with no center displacement, and System Events reported Changes after handoff.

**Needs human check** — Whether the restored click movement feels subtle enough at normal speed.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Add a short slide to the click zoom · 2026-11-23

**Request / changes** — Layer a subtle zoom and slide onto the existing pane opening. `MainAreaTree.swift` starts the click animation at 92% instead of 94%, offset toward the leading edge by at most 8 pt (less in narrow splits). Same fade, CA layout spring and Reduce Motion behavior; no change to popup gestures.

**Verification** — `scripts/build-app.sh`; `open -n build/Pre.app --args -PreSidebarFixture minimal -PreSwipeDebug YES`; `swift scripts/pointer.swift click 62 90`. Logged start `(265.52,72.56,782.46,610.88)` and end `(239.5,46,850.5,664)`: center moved 8 pt right, 0 vertically. System Events read Changes after handoff.

**Needs human check** — Normal-speed feel of the combined zoom and slide.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Slide from the clicked entry’s direction · 2026-11-23

**Request / changes** — Make the slide more obvious and directional. `SwipeController.PaneOpening` captures the visible row center before placement. `MainAreaTree` starts its CA pane opening toward that point by up to 32 pt (capped at 8% of the shorter pane dimension), preserving the 92% zoom and layout spring.

**Verification** — `scripts/build-app.sh`; `open -n build/Pre.app --args -PreSidebarFixture overflow -PreSwipeDebug YES`; `swift scripts/pointer.swift click 62 90` then `swift scripts/pointer.swift click 62 575`. CA frames showed center displacements of (28.4 right, 14.7 down) and (29.9 right, 11.4 up), respectively, each 32 pt in total.

**Needs human check** — Whether the stronger directional cue feels right at normal speed.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Fade the replaced view in place · 2026-11-23

**Request / changes** — Committed the previous sidebar zoom and design notes (`1343f3e`), then separated insertion and removal transitions for docked cards in `MainAreaTree.swift`. SwiftUI retains the outgoing card for an opacity-only ease-out over `Motion.layoutDuration`. Incoming CA motion and popup transitions are unchanged; no duplicate editor or delayed model mutation.

**Verification** — `scripts/build-app.sh`; `open -n build/Pre.app --args -PreSidebarFixture minimal -PreAnimationScale 16 -PreSwipeDebug YES`; `swift scripts/pointer.swift click 62 90` (Changes), then `swift scripts/pointer.swift click 62 62` (Home). Crops (`screencapture -x -R 423,241,155,43`) before/during replacement retained the old header's 706 sampled edges at zero offset as mean contrast fell 0.529 → 0.494 → 0.068. System Events read Home after handoff. Quit Pre and verified exit.

**Needs human check** — Normal-speed balance between the stationary fade and entering zoom.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Faster pane minimization with an early fade · 2026-11-23

**Request / changes** — `SwipeController.minimizeView` uses the 0.20 s layout spring and matching cleanup rather than the 0.42 s popup spring. `MainAreaTree` fades the entire minimizing card using its interpolated fraction; opacity reaches zero after 45% of the geometry change. Opening, popup gestures and the no-row fallback are unchanged.

**Verification** — `scripts/build-app.sh`; `open -n build/Pre.app --args -PreSidebarFixture minimal`; `swift scripts/pointer.swift click 62 90`, AX press on “Minimize to Sidebar”, then repeat the sidebar click. System Events reported the Changes pane gone after minimize and back after reopening.

**Needs human check** — Normal-speed feel of the shorter exit and earlier fade.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Revert the replacement fade and shorten pane opening · 2026-11-23

**Request / changes** — Restored the transition from `1343f3e` in `MainAreaTree.swift`. Direct sidebar opens now use `Motion.paneOpenDuration` (0.14 s rather than 0.20 s) for the CA zoom/slide and its accompanying layout change. Popup, swipe and unrelated layout timings are unchanged.

**Verification** — `scripts/build-app.sh` succeeded. In `open -n build/Pre.app --args -PreSidebarFixture minimal`, `swift scripts/pointer.swift click 62 90` then `swift scripts/pointer.swift click 62 62` replaced the pane; System Events reported Changes then pre.

**Needs human check** — Normal-speed feel of the shorter spring.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Try 50% minimize shrink · 2026-11-23

**Request / changes** — `MainAreaTree.popupCard` now sizes a minimizing pane independently of its slide toward the row. It reaches half width and height at the existing fade cutoff. Duration stays 420 ms.

**Verification** — `scripts/build-app.sh` built and signed the bundle; `git diff --check` passed. Numerically checked scale at start, halfway to fade-out, at fade-out, and at the row (100%, 75%, 50%, 50%). Normal-speed feel not visually checked.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Tune visible minimize shrink to 30% · 2026-11-23

**Request / changes** — Adjusted the minimize inset in `Sources/Pre/MainAreaTree.swift` so each dimension reaches 70% of its starting value at fade-out. The 420 ms duration and slide toward the row are unchanged.

**Verification** — `scripts/build-app.sh` built and signed the app; `git diff --check` passed. Shrink verified from the interpolation, not visually.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Increase pane minimize shrink · 2026-11-23

**Request / changes** — Doubled the minimizing pane’s inset in `MainAreaTree.popupCard`: by the existing fade cutoff, width and height have decreased by 14.4% instead of 7.2%. No timing, slide or popup changes.

**Verification** — `scripts/build-app.sh` built and signed the bundle; `git diff --check` passed. Normal-speed feel not visually checked; Pre verified exited.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Restore 420 ms sidebar returns · 2026-11-23

**Request / changes** — `SwipeController.minimizeView` and `dismissPopup` use the 420 ms spring duration and matching cleanup. Swipe dismissal retains release velocity using the same duration for SwiftUI and Core Animation. Opening stays at its previous speed; the pane minimize fade and geometry are unchanged.

**Verification** — `scripts/build-app.sh` built and signed `build/Pre.app`; `git diff --check` passed. No visual timing check; Pre verified exited.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Match pane minimize timing to opening · 2026-11-23

**Request / changes** — `SwipeController.minimizeView` now uses `Motion.paneOpen` and schedules cleanup with `Motion.paneOpenDuration`. Timing changes from 200 ms to 140 ms; shrink, fade and popup dismissal are unchanged.

**Verification** — `scripts/build-app.sh` built and signed the bundle. No new visual check for this timing-only adjustment; Pre verified exited.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Reduce the visible shrink on minimize · 2026-11-23

**Request / changes** — `MainAreaTree.popupCard` keeps the row center as the direct minimize destination but interpolates size toward 84% of the pane instead of the row’s dimensions. At the existing fade cutoff (45% travel), the pane is still 92.8% of its original size. Timing, slide, popup gestures and Reduce Motion are unchanged.

**Verification** — `scripts/build-app.sh` built and signed the app. In `open -n build/Pre.app --args -PreSidebarFixture minimal`, clicked Changes with `swift scripts/pointer.swift click 62 90`, pressed “Minimize to Sidebar” through Accessibility, then clicked the same row again. System Events reported the pane gone and then Changes back.

**Needs human check** — Normal-speed feel of the reduced zoom.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 7b · Stage and unstage a hunk · 2026-11-23

**Request** — Proceed with the hunk-staging increment of step 7.

**Changed** — `GitHunkPatch` in EditorCore preserves the patch bytes for the selected hunk. The Staged and Unstaged diff views in `GitWorkspace.swift` send the patch to Git on stdin and refresh after completion. Buttons appear on complete text patches with supported file headers. Rename and mode-change patches keep their whole-file controls.

**Verification** — `swift build`, `scripts/test.sh` (189 tests), and `scripts/build-app.sh` passed. In the signed bundle, opened Changes and used the file row’s Open Unstaged Diff menu item on an MM file with two unstaged hunks. Pressed the first Stage Hunk button via Accessibility. The view refreshed to one button. `git status --short` remained MM, `git diff --cached` contained only the line 2 edit and `git diff` contained only the line 38 edit. Open Staged Diff showed one button. Pressed Unstage Hunk, saw “No differences.” and verified both edits remained in the worktree. Quit Pre and verified exit.

**Needs human check** — Hunk control spacing in narrow popups.

**Note** — Whole-file staging and the combined file preview retain their prior behavior.

**Next** — Implement discard with confirmation and check Cancel and Discard against an MM file with independent staged and unstaged edits.

## Step 7b follow-up · File view segments · 2026-11-23

**Request** — Unify file editing and staged/unstaged review in a segmented file card and keep the combined comparison in the File menu.

**Changed** — `FileViewMode` in EditorCore defines which segments appear. `PopupLayer.swift` renders the shared picker, `MainArea.swift` renders the selected representation and `WorkspaceWindow.swift` remembers the selection per file within the window. Hunk actions use the existing Git diff implementation. DESIGN.md records the file-card behavior.

**Verification** — `swift build`, `scripts/test.sh` (190 tests) and `scripts/build-app.sh` passed. In the signed bundle, clicked the Unstaged row of an MM file, then Stage Hunk. The same card showed “No unstaged changes.” and Git reported only staged edits. Clicked Staged, saw both added lines, invoked File › Compare with Last Commit, then clicked File and verified the editable text area returned. Clicked the Staged row and used its Open as Popup menu item, verifying the staged patch and picker in both placements. Quit Pre and verified exit.

**Needs human check** — Segment fit in very narrow split panes and popups.

**Note** — Comparison appears as a segment only while selected. Files outside the opened main folder still use the standalone Git diff. Markdown preview is a future representation.

**Next** — Add discard with confirmation in Changes. Verify Cancel preserves both diffs of an MM file and Discard removes only its unstaged edits in a scratch repo.

## Design · Future file viewing modes · 2026-11-23

**Request and decision** — Recorded the preference for adding new file viewing modes to the file pane’s segmented control in DESIGN.md, with Staged and Unstaged as the precedent and Markdown preview as a future example.

**Verification** — Reviewed the file-pane paragraph and ran `git diff --check` successfully.

**Next** — Continue step 7 with discard confirmation and verify Cancel and Discard on a partially staged file.

## Step 7b follow-up · Native file-mode chooser · 2026-11-23

**Request** — Use Xcode as a reference for a more native file segment.

**Changed** — The shared pane and popup header in `Sources/Pre/PopupLayer.swift` uses a select-one AppKit segmented control with SF Symbols, per-segment tooltips and accessibility descriptions. The design reference is Apple’s [Xcode 27 editor-mode chooser at 1:40](https://developer.apple.com/videos/play/wwdc2026/258/?time=100). DESIGN.md records the presentation.

**Verification** — `scripts/build-app.sh` produced the signed bundle. Opened a scratch MM file from Changes. System Events reported File, Unstaged and Staged at 90 × 24 pt with Unstaged selected. Clicking Staged selected its segment and showed the staged edit. File › Compare with Last Commit selected the temporary fourth segment at 120 × 24 pt. Clicking File returned the editable text area. Inspected one crop via `scripts/capture-window.sh /tmp/pre-picker-toolbar.png 892,48,185,42`. Quit Pre and verified exit.

**Needs human check** — Whether the dashed and checked square icons communicate Unstaged and Staged at a glance.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Step 7b follow-up · Xcode-style flat file chooser · 2026-11-23

**Request** — Make the File/Unstaged/Staged chooser look more like the latest Xcode toolbar groups, without much shadow; mostly but not fully flat.

**Changed** — `FileModePicker` in `Sources/Pre/PopupLayer.swift` is now SwiftUI instead of `NSSegmentedControl`. It's a capsule (white in light mode, 7% white in dark mode) with a 0.5 pt separator edge and a 6% black shadow with a 1.5 pt radius. Each 34 × 24 pt symbol shows a gray `.fill.secondary` pill when selected and a quaternary fill on hover. A thin separator sets the temporary Comparison segment apart. Tooltips, accessibility labels and the selected trait remain. DESIGN.md wording updated.

**Verification** — `swift build` and `scripts/build-app.sh` passed. In a scratch repo `/tmp/pre-seg` with an MM file, opened mm.txt. File › Compare with Last Commit showed four segments with the separator (dark crop `build/screenshots/seg-dark.png`). Relaunched with `-NSRequiresAquaSystemAppearance YES`. Clicking the Staged button through Accessibility selected its pill (`build/screenshots/seg-light.png`). Quit Pre and verified exit.

**Needs human check** — Whether the dark-mode lift (7% white) and the light-mode shadow are the right strength, given that the white capsule sits on a white pane header in light mode.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Sidebar · Fixed icon colors · 2026-11-23

**Request** — Stop tying sidebar icon colors to the system accent color.

**Changed** — `SmartEntry.iconStyle` in `Sources/Pre/SmartEntrySidebar.swift` is now used in `SmartEntryRow`. Chats are purple, builds indigo and `.swift` files orange (matched on the URL, or the title when there's no URL). Everything else uses `.secondary` gray. Emphasized selection still draws icons white. The accent color remains for the selection pill, focus, drop targets and the needs-you badge. DESIGN.md §Sidebar records the rule.

**Verification** — `swift build` and `scripts/build-app.sh` passed. `open build/Pre.app --args -PreSidebarFixture midTask`, then cropped the sidebar to `build/screenshots/sidebar-icons.png`. Folders, Changes, terminal, commit and recently closed showed gray, chats purple, the build indigo, and Lexer.swift and Tokens.swift orange. Quit Pre and verified exit.

**Needs human check** — Whether the system purple for chats is too loud, and whether the orange Swift icon next to the orange `M` badge is acceptable. Light-mode colors weren't checked.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Sidebar · Neutral icons · 2026-11-23

**Request** — The per-kind colors (orange Swift, purple chats, indigo builds) seemed arbitrary and confusing to new users.

**Changed** — Removed `SmartEntry.iconStyle`. `SmartEntryRow` draws every icon in `.secondary`, or white on an emphasized selection. DESIGN.md §Sidebar now says the symbol shape identifies the kind and color appears only for state.

**Verification** — `swift build` and `scripts/build-app.sh` passed. Opened `build/Pre.app --args -PreSidebarFixture midTask` and cropped the sidebar. Every icon was gray, while badges such as needs-you, the failed build and `M` kept their colors. Quit Pre and verified exit.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Step 7 · Discard with confirmation · 2026-11-23

**Request** — Continue step 7: discard changes with confirmation.

**Changed** — New `Sources/EditorCore/GitDiscard.swift`: `restore(_:)` builds `git restore --worktree --` for tracked unstaged files (both paths for a worktree rename, skipping conflicts and untracked), `untracked(_:)` lists files to trash, `hunkArguments` reverses one hunk with `git apply -R -`, and `prompt(for:)`/`hunkPrompt(file:)` give the alert text. `Sources/Pre/GitWorkspace.swift` adds `discard(_:)`, `discardHunk(_:file:)` and a warning sheet with a destructive confirm button. Cancel is the Return default so Return never destroys work. UI: an `arrow.uturn.backward.circle` button and a Discard Changes… menu item on Unstaged/Untracked rows, Discard All… in those headers, and Discard Hunk… beside Stage Hunk in unstaged diffs, including the file card's Unstaged segment. Untracked files go through `FileManager.trashItem`; failures show in the Changes error row.

**Verification** — `scripts/test.sh`: 193 tests passed, including three new ones in `GitIndexCommandTests` (an MM file keeps its staged half and the untracked file is left alone, a single hunk is discarded, prompt text). In `build/Pre.app` with `/tmp/pre-discard` (`mm.txt` MM, `new.txt` untracked), the row's discard button showed “Discard changes to “mm.txt”?” / “Unstaged edits will be lost. Staged changes are kept.”. Cancel left `MM` with both diffs. Discard left `M ` with the file at its staged content, and the view refreshed. Untracked new.txt showed “Move to Trash” and left the status (listing `~/.Trash` isn't permitted from the terminal). Discard Hunk… in the Unstaged segment restored the file to its staged content. Quit Pre and verified exit.

**Needs human check** — That Return in the discard sheet cancels (set in code, not exercised). Whether the uturn icon beside the stage button reads clearly. That an open, unmodified editor on a discarded file reloads through disk sync.

**Note** — Discard never touches the index; Staged rows have no discard. Conflicted files are excluded.

**Next** — Commit from the Changes view; see Current state.

## Step 7 · Commit from Changes · 2026-11-23

**Request** — Proceed on step 7 (Next: commit from the Changes view).

**Changed** — New `Sources/EditorCore/GitCommit.swift`: `arguments` (`commit --quiet --cleanup=whitespace -F -`), `message(_:)`, `blocker(message:status:)` (conflicts, nothing staged, blank message) and `isBlank(_:)`. In `Sources/Pre/GitWorkspace.swift`, `runGitAction` now returns success, `commit()` runs the commit and clears `commitMessage` only if it succeeded and the text didn't change in the meantime. `CommitBox` (a vertical text field up to 8 lines, a caption with the staged count or the blocker, and a Commit button with ⌘Return) sits under the branch line. `WorkspaceWindow.swift` holds `commitMessage`/`isCommitting` on the model, so the draft survives the view closing.

**Verification** — `scripts/test.sh`: 196 tests passed, including three new ones in `GitIndexCommandTests` (only staged files are committed and the message `-n #12 Fix` plus a body is kept as typed; blockers for unstaged-only and conflicted status; first commit). In `build/Pre.app` with `/tmp/pre-commit` (`staged.txt` staged, `unstaged.txt` unstaged), I opened Changes, typed `-n Commit staged only` and pressed ⌘Return. `git show --name-only HEAD` listed only `staged.txt`, `unstaged.txt` stayed ` M`, the field cleared to its placeholder, the caption read “Stage changes to commit.”, the badge went 2 → 1, and the sidebar listed the new commit above `base`. Then, with a pre-commit hook that exits 1 and `unstaged.txt` staged, typing `Second` and pressing ⌘Return showed “hook says no” in the error row, kept `Second` in the field and made no commit. I quit Pre and checked that it exited.

**Needs human check** — The commit box's look and placement above the groups. Multi-line entry (Return in the field, ⌥Return for a newline) wasn't exercised. ⌘Return when two Changes views are open (a pane and a popup) wasn't exercised.

**Note** — Messages aren't comment-stripped, so `#` lines are kept. No amend, sign-off or AI-prefilled message yet (prefill belongs to step 17 and stays user-confirmed).

**Next** — Branches; see Current state.

## Step 7 · Create and switch branches · 2026-11-23

**Request** — "yes" to starting branches after commit.

**Changed** — New `Sources/EditorCore/GitBranch.swift`: `listArguments`/`names(_:)` (NUL-separated `for-each-ref`), `switchArguments(_:)` (`switch --no-guess -- <name>`) and `createArguments(_:)` (`switch --create`, nil for blank or dash-led names). In `Sources/Pre/GitWorkspace.swift`, `GitWorkspace.branches` is filled during `refreshGit`, `switchBranch(_:)` runs the switch, `newBranch()` shows an NSAlert sheet with a text field (Create/Cancel), and the Changes view's branch line is a borderless `Menu` with checked branch toggles, a divider and New Branch…. Ahead/behind text sits beside it in secondary color. New `scripts/ax-menu.swift` drives such menus.

**Verification** — `scripts/test.sh`: 198 tests passed, with two new ones (create `feature/x`, list, a switch blocked by a local edit, switch back; dash-led names rejected). In `build/Pre.app` with `/tmp/pre-branch`, the menu listed `main ✓` and New Branch…. Creating `feature` made `git branch --show-current` print `feature` and the menu showed `feature ✓`. Choosing `main` switched back. With `a.txt` committed differently on `feature` and edited locally on `main`, choosing `feature` showed Git's "would be overwritten by checkout … Aborting" in the error row, stayed on `main` and kept ` M a.txt`. Naming a branch `bad name` showed "fatal: 'bad name' is not a valid branch name" and created nothing. I quit Pre and checked that it exited. (A Pre the human launched during the session was quit under standing permission, so the new build could be checked.)

**Needs human check** — The look of the branch menu (icon plus chevron) above the commit box. Return in the New Branch sheet creating the branch (driven with Return here, so likely fine) and Esc cancelling. Switching with many branches (no search or scrolling yet).

**Note** — Only local branches are listed; checking out a remote-only branch waits for fetch/pull/push. No delete or rename. Detached HEAD shows `(detached) <oid>` in the menu label and nothing checked.

**Next** — Fetch, pull and push; see Current state.

## Step 7 · Delete branch · 2026-11-23

**Request** — Add deleting branches (it wasn't in PLAN step 7; now added there).

**Changed** — `Sources/EditorCore/GitBranch.swift`: `deleteArguments(_:force:)` (`branch -d|-D -- name`) and `failedAsUnmerged(_:)`. `listArguments` now uses `%(refname:lstrip=2)`, because `refname:short` gave `heads/work` when a tag shared the branch name, which broke switching to or deleting it. `Sources/Pre/GitWorkspace.swift`: `deleteBranch(_:)` and a Delete Branch submenu in the branch menu. The discard confirmation sheet became the shared `confirmDestructive`, with Cancel as the Return default. The Delete Anyway prompt clears the refused-delete error first so nothing stale shows after Cancel.

**Verification** — `scripts/test.sh`: 199 tests passed, including `listsAndDeletesBranchesRefusingUnmergedUntilForced` (a tag sharing a branch name, a merged delete, an unmerged refusal then `-D`, and the current branch refused for another reason). In `build/Pre.app` with `/tmp/pre-branches` (`main` current, `merged`, unmerged `work` plus a `work` tag), branch menu › Delete Branch › work: Cancel kept it. Delete showed “work” has commits that aren’t merged / Delete Anyway, and Cancel kept it with no error row. Repeating with Delete Anyway removed it. Deleting merged took one confirmation. `git branch` ended with only `main`. Quit Pre and verified exit.

**Needs human check** — Whether a submenu is the right place for delete, versus a context menu on each branch.

**Next** — Fetch, Pull and Push; see Current state.

## Step 7 · Commit modes · 2026-11-23

**Request** — Add commit modes to the commit box (amend, auto add, auto stage and so on), based on the most common usage patterns, in one intuitive design.

**Design** — Modelled on VS Code's smart commit, GitHub Desktop's undo, and the amend checkbox in Xcode, Fork, Tower and Sublime Merge. One button whose title and caption say exactly what it will do, including what is left out. Scope: Automatic (default: staged if anything is staged, else every tracked change; never sweeps in new files), Staged Only, All Tracked Changes (`commit --all`, "auto stage"), All Including New Files (`add --all` first, "auto add"). Amend fills an empty field with the last message (unchecking removes an unedited prefill). With Automatic it only adds staged files, so with nothing staged it rewords. The caption warns “Already pushed, so you’ll need to force push.” when the branch isn't ahead of its upstream. The ⋯ menu has Sign Off (`--signoff`) and Skip Hooks (`--no-verify`); active options are listed in the caption. After a commit, the caption reads “Committed abc1234. Undo”. Undo runs `reset --soft` to the previous HEAD (`update-ref -d HEAD` after a first commit), keeps the changes staged, and returns the message to the field (not after an amend). Options are kept for the window's session. DESIGN.md §Main area has a short **Committing** paragraph.

**Changed** — `Sources/EditorCore/GitCommit.swift`: `CommitScope`, `CommitOptions`, `CommitHead`, `CommitPlan`, `GitCommit.plan(message:status:options:head:)`, `undoArguments(previous:)` and `GitStatus.headIsPushed`. `Sources/Pre/GitWorkspace.swift`: `commit()` follows the plan, plus `setAmend(_:)`, `undoLastCommit()`, `MadeCommit`, `GitWorkspace.head` and the new `CommitBox` layout. `Sources/Pre/WorkspaceWindow.swift`: `commitOptions`, `lastCommit` and `amendPrefill`.

**Verification** — `scripts/test.sh`: 202 tests passed, including `commitScopesTakeInWhatTheySay`, `amendsRewordsAndUndoes` and `undoesTheFirstCommitAndReadsPushState`, all against real repos. In `build/Pre.app` with `/tmp/pre-cmodes`, with `u.txt` modified and `n.txt` new and nothing staged, the box showed “Automatic: All”, “Commit All” and “1 changed file, new files left out”. ⌘Return committed only `u.txt`. The caption showed “Committed cc57f6b. Undo”, and clicking Undo returned the branch to `base` with `u.txt` staged and “edit u” back in the field. After committing again, checking Amend filled “edit u” and the button became Amend. Replacing the text and pressing ⌘Return reworded the commit in place (`a95a65b edit u, reworded`). With an MM `u.txt`, the box read “Automatic: Staged” and “1 staged file, other changes left out”. Choosing All Including New Files showed “2 files, including 1 new”, and committing took `n.txt` plus the worktree `u.txt` (3), leaving the tree clean. Quit Pre and verified exit.

**Needs human check** — The look of the controls row (scope menu, Amend, ⋯, button) and the accent Undo link (changed after the last capture). Whether Automatic should be the default for you. Sign Off, Skip Hooks and the pushed-amend warning were tested only in `EditorCore`, not in the app.

**Note** — Once, `osascript … quit` returned but Pre kept running with no sheet. A second quit worked, and the cause is unknown. If a scripted quit hangs, retry the quit rather than waiting forever. Commit & Push belongs with the push work.

**Next** — Fetch, Pull and Push; see Current state. Add Commit & Push to the ⋯ menu once push exists.

## Step 7 · Fetch, pull and push · 2026-11-23

**Request** — "proceed step 7" (Next: explicit Fetch, Pull and Push, then Commit & Push).

**Design** — Three borderless icon buttons at the right of the branch row: Fetch (`fetch --all --prune`), Pull (↓ with the behind count) and Push (↑ with the ahead count). Help text names the upstream, or says where a branch without one will be published. Only one remote command runs at a time, and a spinner with "Pushing…" shows while it does. Pull merges (`--no-rebase`) unless the user set `pull.rebase`/`pull.ff`, in which case Git decides. A push rejected because the remote is ahead opens a sheet with Pull, Force Push (`--force-with-lease`, destructive) and Cancel. While Git is mid-merge or mid-rebase, a row reads "Merging · Resolve conflicts, then commit." with Abort… (confirmed), plus Continue for a rebase. The commit field fills with `MERGE_MSG`, and the button becomes Commit Merge, which works even if the resolution staged nothing new. Committing during a rebase is blocked, and Undo is hidden during either. The ⋯ menu has "<Commit title> & Push".

**Changed** — New `Sources/EditorCore/GitRemote.swift` (`GitRemote` arguments, `rejectedAsBehind`, `sshCommand`, `remotes`, and `GitOperation` probe, abort, continue and `mergeMessage`). `GitStatus` gains `upstream`, `ahead` and `behind`. `GitCommit.plan` takes `operation:`. `Sources/Pre/GitWorkspace.swift`: `GitWorkspace.remotes`, `operation`, `pushArguments` and `pushTarget`. Also `fetch()`, `pull()`, `push()`, `pushNow()` (the rejection sheet), `abortOperation()`, `continueOperation()` and `commit(thenPush:)`. `runGitAction` sets `GIT_EDITOR=true` and takes extra environment. Refresh reads `git remote` and the merge/rebase state. There is a new `RemoteButtons` view and an operation row. `WorkspaceWindow.swift`: `remoteAction` and `mergePrefill`. New `scripts/ax-press.swift`; `scripts/ax-menu.swift` takes an optional menu label. New `Tests/EditorCoreTests/GitRemoteTests.swift`.

**Verification** — `scripts/test.sh`: 207 tests passed. The 5 new ones run against a bare remote and two clones: publish, then push and pull from the other clone; a rejected push followed by a conflicting pull that ends in a merge commit with nothing new staged, then a push; with `pull.rebase=true`, a conflicting rebase is aborted and a force push with lease goes through; an unreachable remote; argument choice. In `build/Pre.app` with `/tmp/pre-remote/{remote.git,a,b}`, driven with `scripts/ax-press.swift`:
- Push sent `base` (the upstream had been configured before the remote branch existed).
- After a commit and push from `b`, Fetch showed ↓ 1, and Pull fast-forwarded `f.txt` to "from b".
- After a conflicting push from `b`, I typed "a edit" and chose ⋯ › Commit All & Push. It committed, the push was rejected, and the sheet showed Pull / Force Push / Cancel. Pull stopped on `UU f.txt`. The view showed "Merging · Resolve conflicts, then commit." with Abort… and the field filled with "Merge branch 'main' of /tmp/pre-remote/remote". Commit Merge was disabled until Mark Resolved, then made merge `f879e96`, and Push sent it.
- After a shell amend, Push → Force Push put `d81d26c` on the remote.
- A new branch `feature` with no upstream: Push gave `feature...origin/feature`.
- With origin pointing at a missing path, Fetch and Push showed "fatal: '/tmp/pre-remote/gone.git' does not appear to be a git repository…", and the buttons stayed enabled.

Quit Pre and verified exit.

**Failed authentication and conflicts (PLAN note)** — Nothing ever prompts.
- HTTPS to a missing GitHub repo failed within about 1 s with "fatal: could not read Username for 'https://github.com': terminal prompts disabled".
- SSH authenticated with the agent key and showed GitHub's "ERROR: Repository not found."
- An unknown host key under BatchMode fails at once with "Host key verification failed." (shell check with `UserKnownHostsFile=/dev/null`).
- Conflicts surface in the Conflicts group with the merge or rebase row described above.

**Needs human check** — See Current state (the look of the remote buttons and the Merging row, and real authenticated remotes). The Rebasing row and Continue were tested only in `EditorCore`, not in the app.

**Note**
- Before the fixes, the conflict error row showed only the fetch report, because Git prints CONFLICT to stdout; `pull --quiet` fixed it. Before the fixes, Undo was also offered mid-merge.
- There is no Stop for a hung network command yet, and remote-only branches still can't be checked out from the branch menu.
- A `scripts/test.sh --filter "A|B"` run once sat idle for 10 minutes with no git child running; the full run and a single-suite filter both finished in about 1 s. If a filtered run stalls, kill it and run the suites one at a time.
- PLAN.md still lists steps 5–7 under Remaining; they are all done.

**Next** — Step 8; see Current state.

## Plan · Core editor before agents · 2026-11-23

**Request** — Finish core editor functions before agents so the agent design sees a complete editor: settings, commands, terminal, build tasks and worktrees. Then: "proceed with the recommendation", and add AFM integration before the remote agents and in find in files.

**Changed** — `PLAN.md`: steps 5–7 moved to `docs/archive/PLAN-completed-steps.md`. The remaining steps were renumbered 8–23 (see Current state › Plan order). Old step 8 is split into the spike (8) and the chat UI (17). Old step 17 is split into deterministic ⌘K and Just type (10) and AFM3 (16). Project-wide search left the non-goals (replace stays out). The Foundation now lists three model uses. `DESIGN.md`: model uses include find-in-files search proposals (a new row in the Intelligence table), worktrees open in their own window, and the terminal embeds SwiftTerm. Step references were updated in `PreFolder.swift`, `WorkspaceWindow.swift`, `UnifiedInputBox.swift` (comments only) and the interface-intelligence skill.

**Verification** — Documentation only; no build or tests run.

**Note** — Decisions from this conversation: SwiftTerm becomes the first bundled dependency (confirm it builds with the Command Line Tools at the start of step 13). Each worktree opens in its own window. Settings are layered JSON files (defaults, then global, then `.pre/settings.json`), and the Settings scene edits the global file. Find-in-files AFM3 only proposes a search for the user to edit and run, and may reorder result files. It never waits on the model or invents results.

## Sidebar · Right-swipe Git badge to peek diff popup & preserve mode on minimize · 2026-11-23

**Request** — Allow right-swiping a file sidebar entry's interactive Git status badge to peek its Git diff as a no-segment popup (for both closed and open files) without changing the file's stored view mode, and preserve a file's view mode when minimized or replaced by another entry (resetting only on Close View, sidebar close, or clicking an already-focused row).

**Changed** — `Sources/EditorCore/FileViewMode.swift`: simplified `modeAfterRowClick(current:isFocusedView:isSplitting:)` so minimized and unfocused views preserve `current` on click while closed/replaced views (`current == nil`) open `.file` and already-focused clicks reset to `.file`. `Sources/EditorCore/MainAreaState.swift`: added `Popup.keepsView`, `openPopup(_:keepsView:)` (leaves already-open views in place during read-only peeks), and existing-view focus in `expandPopup()`. `Sources/EditorCore/SwipeTracker.swift`: added `peekMode` to `CardSwipeTarget.sidebar` and `gitBadge` matching in `CardSwipeTarget.at(...)`. `Tests/EditorCoreTests/`: updated `GitStatusTests.swift`, added `peekPopupKeepsOpenViewAndExpandingFocusesIt` in `PopupPlaceTests.swift`, and added badge-target tests in `SwipeTrackerTests.swift`. `Sources/Pre/GitWorkspace.swift`: added `FileViewMode.peekChangesTitle` (`"Peek Unstaged/Staged Changes"`). `Sources/Pre/MainArea.swift`, `PopupLayer.swift`, `MainAreaTree.swift`: threaded popup-scoped `peekMode` (hiding `FileModePicker` in all badge-peek popups while keeping it on normal popups/panes, keeping both the open pane and floating peek card in `MainAreaTree` with distinct `Card.id`, and preserving `peekMode` on drag-drop). `Sources/Pre/SwipeController.swift`, `SmartEntrySidebar.swift`, `WorkspaceWindow.swift`, `SidebarCloseUI.swift`: registered symmetric full-height (`padding(.horizontal, 12)`, `minHeight: 32`, `.padding(.trailing, -12)` stopping ~3.5 pt before the sidebar divider) interactive `GitBadgeHitRepresentable.HitView` instances in `SwipeController.gitBadgeViews`, with a sidebar-wide passive `SidebarBadgeHoverTracker` (`updateGitBadgeHover`) and overflow click routing (`beginOverflowGitBadgePress`) past SwiftUI's row host `visibleRect`/`hitTest` clip so hover, click, and right-swipe share one exact symmetric target while keeping `InteractiveGitBadge`'s visual hover pill compact, routed right-swipes on the badge to open a no-segment diff peek popup, added `"Peek Unstaged/Staged Changes"` to the row context menu, promoted `peekMode` into `fileModes` only on expand/drop, and replaced `syncSelection()`'s `pruneFileModes()` with explicit clears on `closeView`, `SidebarCloseUI.close`, `discardDeletedFile`, and `dropMissingFiles` so minimizing via `−`/popup dismissal or replacing a view by clicking another entry preserves `fileModes` (and avoids flashing back to `.file` mid-shrink). `DESIGN.md` §2: documented the no-segment diff peek and minimized-mode preservation under **One place at a time**, **Swipe right**, and **Badge shortcuts**.

**Verification** — `scripts/test.sh`: 228 tests in 23 suites passed. Built `build/Pre.app` (`scripts/build-app.sh`) and ran 29 automated trackpad swipe (`scripts/swipe.swift`) + AX assertions in a scratch Git repo (`MM both.txt`, `M  staged.txt`): (1) right-swiping closed `both.txt`'s `◐ M` badge opened `Popup: both.txt` with `Stage Hunk` and zero `FileModePicker` buttons, and dismissing kept no mode icon and clickable badge; (2) right-swiping open `both.txt`'s badge opened the same no-segment `Popup: both.txt` over `View: both.txt` without disturbing `.file`; (3) minimizing `both.txt` in Unstaged (`−`) preserved the sidebar `Unstaged` icon and non-interactive badge; (4) row-body right-swipe on minimized Unstaged `both.txt` opened a normal popup *with* `FileModePicker` (`File`, `Unstaged`, `Staged`) and dismissing preserved Unstaged; (5) clicking minimized Unstaged `both.txt` restored Unstaged, and a 2nd click (focused) reset to `.file` and restored badge clickability; (6) replacing `both.txt` in Unstaged by clicking `staged.txt` preserved `both.txt`'s Unstaged mode icon and non-interactive badge, and clicking `both.txt` restored Unstaged; (7) `Close View` (`×`) reset `both.txt` to `.file` and restored badge clickability; (8) symmetric full-height badge hit target measured `35×32 pt` (`M`) and `47×32 pt` (`◐ M`, `localMaxX = 225.5` vs divider `229.0`); `-PreSwipeDebug` hover sweep confirmed hover ON at `(maxX-1.5, minY+1.5)`, `(maxX-1.5, maxY-1.5)`, and `(minX+1.5, minY+1.5)` and OFF at `maxX+2`; clicks at all corners plus outer-trailing right-swipe all worked. Quit Pre and verified exit.

**Needs human check** — Physical trackpad ergonomics of hovering, clicking, and starting a right-swipe on the full-height (`32 pt`) Git status badge hit target vs. accidental badge peeks near the right edge of a closed row.

**Note** — Uncommitted along with the click-to-reset and non-interactive-badge changes (waiting for commit request).

**Next** — Step 9 (Settings); see Current state.

## Sidebar · Click to reset file view mode · 2026-11-23

**Request** — Commit the sidebar view-mode icon indicator (`0b3100f`), implement clicking a file's sidebar row to reset its view mode to the default File view, and make the rightmost Git status badge unclickable while the entry is already in a Git view.

**Changed** — `Sources/EditorCore/FileViewMode.swift`: added `FileViewMode.isGitView`, `badgeShortcutTarget(for:currentMode:)` (`nil` when already in a Git view), and `modeAfterRowClick(current:isOpenInView:isFocusedView:isSplitting:)` (closed files always open in `.file`, clicking an already-focused view without splitting resets to `.file`, focusing an unfocused open view or splitting preserves its mode). `Tests/EditorCoreTests/GitStatusTests.swift`: added `badgeShortcutTargetBecomesNilWhenAlreadyInGitView()` and `fileViewModeAfterRowClickResetsFocusedAndClosedFiles()`. `Sources/Pre/WorkspaceWindow.swift`: added `gitBadgeShortcutMode(for:)`, pruned stale `fileModes` in `syncSelection()`, cleared `fileModes` on `restoreArea` and fixture-source switches, and migrated keys in `followRenames`. `Sources/Pre/SmartEntrySidebar.swift`: `SidebarEntryRow.open(splitting:)` applies `modeAfterRowClick`; `SidebarEntryRow` uses `gitBadgeShortcutMode(for:)` so the Git badge drops its hover pill, tooltip, `AXButton`, hit overlay, and context-menu shortcut while a Git view is active (clicks over it pass through to the row), and `openChanges()` clears `badgeInteraction` synchronously. `DESIGN.md` §2: recorded the mode icon, non-interactive badge in Git views, and click-to-reset rule under **Badge shortcuts**.

**Verification** — `scripts/test.sh`: 227 tests in 23 suites passed. Built `build/Pre.app` (`scripts/build-app.sh`) and ran automated AX + pointer assertions in scratch Git repos (`MM both.txt`, `M  staged.txt`): verified badge-click → Unstaged, focused row-click → reset to `.file`, stale-mode pruning on replace, split-pane focus-then-reset, and badge non-interactivity (no `AXButton` in Unstaged or Staged, clicking over the unclickable badge passes through to reset to `.file`, and returning to `.file` via row click or the card's `File` segment restores badge clickability). Quit Pre and verified exit.

**Needs human check** — Feel of single-click reset on a focused row vs. two-click focus-then-reset in a split layout.

**Note** — Uncommitted per standing rule ("commit only when the human asks"). `0b3100f` holds the prior view-mode icon indicator commit.

**Next** — Step 9 (Settings); see Current state.

## Sidebar · Non-default file view mode indicator · 2026-11-23

**Request** — Commit the clickable Git badge step (`f92f147`), then implement only a compact sidebar indicator showing a file entry's current view mode when it isn't the default `.file` mode, using the view mode's icon instead of a text tag.

**Changed** — `Sources/EditorCore/FileViewMode.swift`: added `FileViewMode.sidebarLabel` (`nil` for `.file`, `"Unstaged"`, `"Staged"`, `"Compare"`, used for tooltips and VoiceOver). `Tests/EditorCoreTests/GitStatusTests.swift`: added `fileViewModeSidebarLabelOmitsDefaultFileMode()`. `Sources/Pre/PopupLayer.swift`: made `FileViewMode.symbol` internal (`square.dashed`, `checkmark.square`, `rectangle.split.2x1`). `Sources/Pre/SmartEntrySidebar.swift`: `SmartEntryRow` shows the 11 pt secondary `FileViewMode.symbol` icon right after the filename whenever `window.fileModes[entry.id]` is non-default (fixed width so long filenames middle-truncate gently instead of hiding the icon), and includes the mode label in `.help(...)` and `accessibilityLabel`.

**Verification** — `scripts/test.sh`: 225 tests in 23 suites passed. Built `build/Pre.app` (`scripts/build-app.sh`) and verified in a scratch repo (`both.txt`, `staged.txt`, `SmartEntrySidebar.swift`, `clean.txt`): confirmed `checkmark.square` beside `staged.txt`, `square.dashed` beside `SmartEn…bar.swift` and `both.txt`, no icon on `clean.txt`, matching AX labels, and indicator disappearing when switching back to `File`. Quit Pre and verified exit.

**Needs human check** — Icon size/weight and spacing in light mode and on accent-selected rows; whether clicking the row should later reset to `.file` on first/second click.

**Note** — Click behavior and `fileModes` retention on close were intentionally left unchanged for now.

**Next** — Step 9 (Settings); see Current state.
## Sidebar · Clickable Git status badge & staged annotations · 2026-11-23

**Request** — Ask whether making a file sidebar entry's Git status icon clickable to jump straight to its changes is a good idea; confirm `DESIGN.md` doesn't restrict rows to a single target (and document badge shortcuts there), implement with one predictable target, and replace the two-column offset for staged vs. unstaged with a single right-aligned letter plus a leading staging annotation (`✓` for staged, half-filled circle for partially staged).

**Changed** — `DESIGN.md` §2: documented **Badge shortcuts**. `Sources/EditorCore/FileViewMode.swift`: `FileViewMode.defaultChanges(for:)` returns `.unstaged` whenever unstaged, untracked, or conflicted changes exist (including `MM`), else `.staged`, else `nil`. `Tests/EditorCoreTests/GitStatusTests.swift`: `defaultChangesModePicksOnePredictableSide()`. `Sources/EditorCore/GitColors.swift` & `Tests/EditorCoreTests/GitColorsTests.swift`: replaced `GitStatusColors.columns(_:)` with `GitStatusColors.badge(for:)`, `GitStatusBadge` (with natural `accessibilityDescription`), and `GitStagingState` (`.unstaged`, `.staged`, `.partial`). `Sources/Pre/GitWorkspace.swift`: `FileViewMode.showChangesTitle` and updated `GitStatusLabel` (single right-aligned letter in an 11 pt column with leading `checkmark` for staged and `circle.lefthalf.filled` for partially staged; `compact: true` omits the annotation inside Changes groups). `Sources/Pre/WorkspaceWindow.swift`: `defaultChangesMode(for:)`. `Sources/Pre/SmartEntrySidebar.swift`: `BadgeInteractionState`, `InteractiveGitBadge`, `GitBadgeHitRepresentable` (`AXButton`, tooltip, tracking area, passthrough for right-clicks/modifier clicks/swipes), `"Show Unstaged/Staged Changes"` context menu item, and natural VoiceOver badge text. `.agents/skills/source-control/SKILL.md`: recorded the single-letter + staging annotation convention.

**Verification** — `scripts/test.sh`: 224 tests in 23 suites passed (including `defaultChangesModePicksOnePredictableSide` and `statusBadgesUseSingleLetterWithStagingAnnotation`). Built `build/Pre.app` (`scripts/build-app.sh`) and verified against a 6-file scratch repo (`unstaged.txt`, `staged.txt`, `both.txt`, `new.txt`, `added.txt`, `clean.txt`): all status letters (`M`, `?`, `A`) share the exact right edge (`x = 217` on all badge buttons) with `✓` on staged and `◐` on partially staged, hover pills center cleanly on both single-letter and annotated badges (unselected and accent-selected), pointer clicks open Staged for `staged.txt` and Unstaged for `unstaged.txt` and `both.txt`, and right-clicks on badges open the row context menu with `"Show Unstaged/Staged Changes"`. Quit Pre and verified exit.

**Needs human check** — Hover/press pill and `✓`/`◐` badge look in light mode and on a physical pointer; whether `FileExplorer` rows should also make their Git status badge clickable.

**Note** — Clicking the row body continues to preserve `fileModes[entry.id]`; only clicking the Git status badge (or the context menu item) switches to `defaultChangesMode(for:)`. Updating `GitStatusLabel` automatically applies the new single-letter + staging annotation to `FileExplorer` rows too.

**Next** — Step 9 (Settings); see Current state.
## Step 8 · Agent spike · 2026-11-23

**Request** — Proceed with PLAN.md step 8 (agent spike: fixtures and common event model in `EditorCore`, no UI). User also noted their subscriptions are at limit and instructed not to send automated questions directly through subscription CLIs (may violate terms).

**CLI versions, flags, session IDs, approvals and sign-in**
- **Claude Code `2.1.329`** (`/Users/ccui/.local/bin/claude`):
  - Flags: `-p --output-format stream-json --verbose [--include-partial-messages] --permission-mode <manual|acceptEdits|plan|dontAsk|auto> [--model <m>] [--effort <low|medium|high|xhigh|max>] [--add-dir <dir> ...] [--resume <session_id>]`. One-shot passes `--permission-prompts none -- <prompt>`; interactive bidirectional mode adds `--input-format stream-json --permission-prompts host` (never pass `--dangerously-skip-permissions` by default).
  - Session ID: `session_id` UUID from `{"type":"system","subtype":"init",...}`; follow-ups use `--resume <session_id>`.
  - Approvals: bidirectional `--input-format stream-json --permission-prompts host` speaks `control_request` (`initialize`, `can_use_tool`) and `control_response` (`behavior: "allow"|"deny"`). One-shot `--permission-prompts none` auto-denies prompting tools and lists them in `result.permission_denials`.
  - Auth & Step 13 sign-in: `claude auth status` prints JSON (`"loggedIn": true|false`, exit 0/1). Sign in via `claude auth login` in a Step 13 terminal. Signed-out runs emit `assistant` `error: "authentication_failed"` and `result.is_error: true`.
  - Cancellation: `SIGTERM` exits `143` (`128+15`); treat exit `130`/`143` without a `result` event as `.cancelled`.
- **Codex CLI `0.171.0`** (`/Users/ccui/.local/bin/codex`):
  - Stable flags: `codex exec --json --sandbox <read-only|workspace-write|danger-full-access> --skip-git-repo-check [--model <m>] [--profile <p>] [--add-dir <dir> ...] -- <prompt>`. Follow-ups: `codex exec resume --json --skip-git-repo-check [--model <m>] -- <thread_id> <prompt>` (`exec resume` inherits sandbox/profile/dirs). Never pass `--dangerously-bypass-approvals-and-sandbox` by default.
  - Session ID: `thread_id` UUID from `{"type":"thread.started",...}`.
  - Approvals: `codex exec` never prompts (even with `-c approval_policy="on-request"`, out-of-sandbox writes fail immediately). Interactive approvals require `codex app-server --stdio` (JSON-RPC 2.0, `[experimental]`, schema inspected offline via `codex app-server generate-json-schema`), which emits `item/commandExecution/requestApproval` and `item/fileChange/requestApproval` (answered with `{"decision":"accept"|"acceptForSession"|"decline"|"cancel"}`), `serverRequest/resolved`, and streaming `item/agentMessage/delta`.
  - Auth & Step 13 sign-in: `codex login status` prints `Logged in using ChatGPT` (exit 0) or `Not logged in` (exit 1). Probe it before launching `codex exec` because unauthenticated `codex exec` retries 401 across WS + HTTPS for ~15s before `turn.failed`. Sign in via `codex login` in a Step 13 terminal.
  - Cancellation: `SIGTERM` exits with signal `-15`.
- **Provider settings list for Step 9**:
  - Shared/per-provider (global + optional workspace override): `agent.defaultProvider` (`claude`|`codex`); `agent.claude.binary` (optional path override), `agent.claude.model`, `agent.claude.permissionMode` (`manual`|`acceptEdits`|`plan`|`dontAsk`|`auto`), `agent.claude.interactiveApprovals` (bool), `agent.claude.effort`; `agent.codex.binary`, `agent.codex.model`, `agent.codex.sandbox` (`read-only`|`workspace-write`|`danger-full-access`), `agent.codex.profile`, `agent.codex.approvalPolicy` (`untrusted`|`on-request`|`never`, for app-server mode). Workspace reference folders map to `--add-dir` automatically (plus optional extra dirs setting if needed).

**Changed**
- `Sources/EditorCore/AgentEvents.swift`: `AgentProvider`, `AgentAuthState`, `AgentAuthProbe` (`parseClaudeStatus`, `parseCodexStatus`), `AgentUsage`, `AgentToolActivity`, `AgentFileEdit`, `AgentApprovalRequest`, `AgentApprovalDecision`, `AgentPermissionDenial`, `AgentFailureKind`, `AgentEvent`, `AgentBadgeState`, and `AgentRunState` reducer.
- `Sources/EditorCore/AgentStreamParser.swift`: `AgentStreamParser` protocol, `AgentStreamDecoder` (reusing `LineStreamDecoder` for arbitrary byte chunks), and shared JSON helpers.
- `Sources/EditorCore/ClaudeEventParser.swift`: `ClaudePermissionMode`, `ClaudeLaunchOptions`, `ClaudeControlCodec`, `ClaudeStreamEventParser`.
- `Sources/EditorCore/CodexEventParser.swift`: `CodexSandboxMode`, `CodexApprovalPolicy`, `CodexLaunchOptions`, `CodexAppServerCodec`, `CodexExecEventParser`, `CodexAppServerEventParser`.
- `Package.swift`: added `resources: [.copy("Fixtures")]` to `EditorCoreTests`.
- `Tests/EditorCoreTests/Fixtures/AgentSpike/`: sanitized fixtures (all 7 Codex fixtures live-recorded; Claude missing-login, `Read` + 429 rate-limit, and `initialize`/SIGTERM live-recorded; Claude `Edit` and `can_use_tool`/`permission_denials` schema-matched supplements documented in `README.md`).
- `Tests/EditorCoreTests/AgentEventModelTests.swift`: 16 tests replaying every fixture, fragmented byte chunks (7/11/13 bytes splitting JSON and multibyte UTF-8 + CRLF/no trailing newline), stderr, malformed lines, missing binary, cancellation, auth probes, launch args, and control codecs.
- `.agents/skills/agent-sessions/SKILL.md`: folded verified CLI findings and the policy against automated prompts on subscription CLIs into the skill.

**Verification** — `scripts/test.sh`: 223 tests in 23 suites passed (1.310 s), including all 16 tests in `"Agent spike fixtures and common event model"`. `swift build` succeeded. Verified Pre is not running.

**Needs human check** — See Current state (optional live check of Claude `Edit`/`--resume`/`can_use_tool` at Step 18 on the human's own account).

**Note** — `codex exec` represents `file_change.changes[].kind` as a string (`"add"|"update"|"delete"`), whereas `codex app-server` represents it as an object `{"type":"...","move_path":...}` with an inline `diff`; both are normalized to `AgentFileEdit`. Keep automated tests strictly on fixtures/mock executables going forward.

**Next** — Step 9 (Settings); see Current state.

## Sidebar · Pin/unpin entries to toggle persistent/dynamic · 2026-11-23

**Request** — Add a pin/unpin action to sidebar entries to make them persistent or dynamic, swapping the left icon to pin/unpin on whole-row hover (with a hover pill directly over the icon; clicking the icon toggles while clicking the title still opens) and allowing any persistent entry to be unpinned except Home when no folder is open.

**Changed** — `Sources/EditorCore/SidebarPins.swift`: added `SidebarPins` (`pinned` in stable pin order, `unpinned` set for demoted built-in persistent entries, `canToggle(_:hasMainFolder:)`, `isPersistent(_:hasMainFolder:)`, `pin`, `unpin`, `toggle`, `rename`, `remove`, `prune`, `apply(to:)`). `Sources/EditorCore/MainAreaState.swift`: persisted optional `pinned` (order-preserving) and `unpinned` arrays in `MainAreaStore.File` with missing-path pruning and empty-save guard update. `Tests/EditorCoreTests/SidebarPinsTests.swift`: added 8 tests covering pin order stability, unpinning/re-pinning built-ins, locked sole-Home rule, rename/dedup/remove, `SidebarSwipeActions`/`SidebarClose` behavior on pinned/unpinned entries, `MainAreaStore` round-trip/pruning, and `SidebarSeparatorPosition` cross-section boundary moves. `Sources/Pre/WorkspaceWindow.swift`, `SidebarCloseUI.swift`: added `@Published var sidebarPins` persisted via `saveArea()`/`restoreArea(main:)` (with `isRestoringArea` guard), applied `sidebarPins` consistently across `sidebarList(source:)`, `entry(id:)`, and `Go` menu `persistentEntries` (keeping unpinned built-ins reachable in `Go`), handled rename/delete/reference-undo migration, and reset `sidebarPins` on fixture source changes. `Sources/Pre/SmartEntrySidebar.swift`, `SwipeController.swift`: added `PinInteractionState`, `LeadingEntryIcon` (invisible 17 pt anchor + overlaid 14 pt `pin`/`pin.slash` inside a 24×24 `cornerRadius: 5` pill so row height never shifts), `PinButtonHitRepresentable` (`33×32 pt` full-height leading hit target covering the `-6.5 pt` leading pill margin through the icon slot with `AXButton` + `"Pin"`/`"Unpin"` tooltip, no focus/selection steal), generalized `SidebarHoverTracker` + `SwipeController.updateSidebarHover`/`clearAllSidebarHover`/`refreshHoverAfterLayout` and shared `SidebarOverflowPressView` for both leading pin buttons and trailing Git badges, and added `"Pin"`/`"Unpin"` to the row context menu. `Sources/Pre/WorkspaceCommands.swift`, `PreApp.swift`: added `SidebarPinCommands` (`View › Pin in Sidebar` / `Unpin from Sidebar`). `DESIGN.md` §2–§3: documented pin/unpin interaction and `Go` menu reachability.

**Verification** — `scripts/test.sh`: 237 tests in 24 suites passed (1.282 s), including all 8 tests in `SidebarPinsTests`. Built `build/Pre.app` (`scripts/build-app.sh`) and ran automated AX + pointer verification: (1) all 11 rows in `midTask` expose `33×32 pt` `Pin`/`Unpin` AX buttons at exact `32 pt` row pitch (`x = 9.5`, zero height change); (2) `-PreSwipeDebug` confirmed whole-row hover over `Tokens.swift` title `(100, 299)` sets `row=file.Tokens.swift icon=nil`, icon hover `(28, 299)` and leading-margin hover `(12, 299)` set `icon=file.Tokens.swift`; (3) cropped screenshot `build/screenshots/pin-icon-hover.png` confirmed clean centering and pill proportions on `Tokens.swift`; (4) clicking leading margin `(12, 299)` pinned `Tokens.swift` to persistent without opening it; clicking icon `(28, 126)` unpinned `Changes` to dynamic; right-click context menu `Pin` pinned `Lexer.swift` after `Tokens.swift`; clicking `Lexer.swift` title + `View › Unpin from Sidebar` returned it to dynamic; `Go` menu listed persistent entries in order plus unpinned `Changes`; (5) in `minimal` fixture (no main folder), `Home` has no `Unpin` button and `View › Unpin from Sidebar` is disabled while `Changes` exposes `Unpin Changes`. Quit Pre and verified exit (`pgrep -x Pre` empty).

**Needs human check** — Whole-row hover pin/unpin icon swap feel and leading-icon hover pill appearance in light mode and on accent-selected rows.

**Note** — Uncommitted per standing rule ("commit only when the human asks").

**Next** — Step 9 (Settings); see Current state.

## Main area · Borderless arrows and immediate history navigation · 2026-11-23

**Request** — Remove the transition when going Back or Forward and simplify the buttons.

**Changes** — HistoryButtons draws the native segmented control without its border or background. WorkspaceWindowModel.navigate disables animations for the pane and selection update, covering clicks, menu jumps and Go shortcuts.

**Verification** — `scripts/build-app.sh` succeeded. In the midTask bundled app, clicked pre, swift-syntax and Changes. Clicked Back then Forward and held each arrow to jump two entries. AX reported swift-syntax, Changes, pre and Changes at the same pane origin immediately after each action. A single header crop confirmed two bare chevrons and the dimmed disabled state. Quit Pre and verified exit.

**Next** — Begin step 9 (Settings) as specified in Current state.

## Main area · Browser-style view history · 2026-11-23

**Request** — Add Back and Forward buttons with press-and-hold lists.

**Changes** — MainAreaLayout tracks replacements per pane and saves both directions with the layout. MainAreaState updates location memory on jumps. HistoryButtons uses a native momentary segmented control in the docked EntryCardContent header. WorkspaceCommands exposes the focused pane's actions under Go with ⌘[ and ⌘].

**Verification** — `scripts/test.sh` passed 229 tests. `scripts/build-app.sh` built and signed Pre. In `open build/Pre.app --args -PreSidebarFixture midTask`, clicked pre, swift-syntax and Changes. Clicked Back and Forward to switch between the last two. Held Back and selected pre, then held Forward and selected Changes. AX confirmed the selected view after each jump and the disabled arrow at each end. ⌘[ returned to swift-syntax. Quit Pre and verified exit with `pgrep -x Pre`.

**Note** — Each split has its own history. The list skips entries currently displayed in another pane and entries unavailable from the workspace. Opening a new destination after going back clears that pane’s forward list.

**Next** — Begin step 9 (Settings) as specified in Current state.

## Sidebar · Button-only hover for pin/unpin icon · 2026-11-23

**Request** — Change the pin button visibility from hover anywhere on the entry to hover on the button only.

**Changed** — `Sources/Pre/SmartEntrySidebar.swift`: collapsed `PinInteractionState` to `isHovered` + `isPressed`, simplified `PinButtonHitRepresentable.HitView` (`setHovered(_:)`, syncing hover via `SwipeController.updateSidebarHover` on drag-cancel `endPress`), and updated `LeadingEntryIcon` so `showsPin` activates only on button hover or press (`interaction.isHovered || interaction.isPressed`). `Sources/Pre/SwipeController.swift`: removed whole-row pin hover tracking (`hoveredRowPinView`, `hoveredRowID`, `pinButtonView(for:in:)`, and `insets` parameter on `clippedWindowFrame`), tracking only `hoveredPinView` inside `updateSidebarHover`/`clearAllSidebarHover`. `DESIGN.md` §2: updated **Pin and unpin** to describe button-only hover.

**Verification** — Built `build/Pre.app` (`scripts/build-app.sh`, exit 0). Launched `build/Pre.app --args -PreSidebarFixture midTask -PreSwipeDebug YES` and verified via AX + pointer moves on `Tokens.swift` (`Pin Tokens.swift` frame `(9.5, 283.0, 33.0, 32.0)`): hovering title `(82.5, 299)` and 2 pt right of button `(44.5, 299)` kept pin hover `nil`; hovering button center `(26.0, 299)` and leading margin `(11.5, 299)` set `pin hover -> file.Tokens.swift`; returning to title cleared `pin hover -> nil`; drag-canceling from button to title cleared hover without pinning; clicking button pinned `Tokens.swift` (`Unpin Tokens.swift`) and refreshed hover onto `Lexer.swift` after layout. Quit Pre and verified exit (`pgrep -x Pre` empty).

**Needs human check** — Button-only hover pin/unpin feel and hit-area ergonomics on a physical pointer.

**Note** — Uncommitted per standing rule ("commit only when the human asks").

**Next** — Step 9 (Settings); see Current state.

## Step 9 · Extensible layered settings · 2026-11-23

**Request** — Note in PLAN.md step 9 that settings must be designed with extensibility, clear scopes and future-proofing (referencing Zed / VS Code patterns), then proceed with step 9.

**Architecture & decisions (PLAN notes for step 10+)**
- **Schema (`SettingsRegistry`)**: Open registry in `EditorCore` (`SettingsSchema.swift`) where each `SettingDescriptor` declares a canonical dotted key, title, one-line description, extensible `SettingSection`, `SettingValueType` (`.bool`, `.int(min:max:)`, `.double(min:max:)`, `.string`, `.enumeration`, `.stringArray`, `.object`), default, `SettingScope`, `SettingAgentPolicy`, deprecation `aliases`, and optional UI placeholder. Typed `SettingKey<T>` handles give compile-time safety; future steps (step 10 keybindings, step 12 excludes, step 13 terminal retention, step 17 agent profiles) register descriptors without touching storage, layering, or UI plumbing. `exportJSONSchema()` emits a Draft 2020-12 JSON Schema with `x-pre-scope`, `x-pre-agentPolicy`, and `patternProperties` for `^(\[[^\]]+\])+$`.
- **Scopes**: `.global` (machine/app-wide only: `environment.pathOverride`, `agent.claude.binary`, `agent.codex.binary`, `intelligence.enabled`; ignored with warning if set in workspace or `[lang]`), `.workspace` (global + `.pre/settings.json`: `editor.theme`, `workspace.keepPreOutOfGit`, `agent.defaultProvider`, `agent.claude.*`, `agent.codex.*`), and `.language` (global + workspace + `[lang]` / `[c][cpp]` overrides: `editor.fontFamily`, `editor.fontSize`, `editor.tabSize`, `editor.insertSpaces`, `editor.wordWrap`, `editor.lineNumbers`).
- **Precedence & provenance**: `default` < `global` < `workspace` < `global [lang]` < `workspace [lang]` (matching VS Code and Zed so language rules like `[go]` tabs survive a workspace top-level default while workspace `[go]` always has final say). `ResolvedSetting` tracks effective value, `SettingSource`, and per-layer values.
- **File locations & JSONC**: Global at `~/Library/Application Support/Pre/settings.json` (overridable for isolated tests via `-PreSettingsPath <path>`), workspace at `<mainFolder>/.pre/settings.json`. Parsed with JSONC support (`//`, `/* */`, trailing commas, `$schema` metadata) and key-by-key fault isolation. `SettingsFile.update` preserves unknown keys, `$schema`, and `[lang]` blocks, elides defaults on global writes (while preserving explicit workspace overrides), and refuses to overwrite syntactically malformed files.
- **Reload & error reporting**: `SettingsManager` watches the global settings folder with `FolderWatcher`; `WorkspaceWindowModel` watches `.pre/settings.json` through its existing workspace `FolderWatcher`. Malformed files and invalid/out-of-scope/unknown keys surface in both the window bottom banner (`PreConfigurationProblemsBanner`, alongside language problems) and the Settings window (`PreSettingsDiagnosticsText` + malformed banner) without dropping valid keys or affecting other layers.
- **Agent access policy (`SettingsAgentBridge`)**: Agents may always read the schema and resolved settings (with provenance). They never silently write settings. `SettingsAgentBridge.checkProposal` allows proposals only for `.proposeChange` keys within valid scope/type and forbids `.readOnly` safeguard/binary keys (`environment.pathOverride`, `agent.*.binary`, `agent.claude.permissionMode`, `agent.claude.interactiveApprovals`, `agent.codex.sandbox`, `agent.codex.approvalPolicy`).

**Changed** — `PLAN.md`: expanded step 9 with extensibility, scope boundaries, JSONC/JSON Schema, and agent access requirements. `Sources/EditorCore/`: added `SettingsValue.swift` (`SettingValue`, `JSONC`, `SettingsParseError`), `SettingsSchema.swift` (`SettingScope`, `SettingAgentPolicy`, `SettingSection`, `SettingValueType`, `SettingDescriptor`, `SettingKey`, `SettingsRegistry` with 21 built-in keys and `exportJSONSchema()`), `SettingsStore.swift` (`SettingsLayer`, `ResolvedSettings`, `EditorSettings`, `SettingsFile`, `SettingsAgentBridge`); extended `ToolSpec`/`ToolResolver` in `ShellEnvironment.swift` with `executableOverride`. `Tests/EditorCoreTests/SettingsTests.swift`: 10 tests covering schema validation, custom registration/aliases, layering/language precedence, scope enforcement, fault isolation, JSONC, malformed files, non-destructive writes, JSON Schema export, and agent policy. `Sources/Pre/`: added `SettingsManager.swift` (with one-time migration from legacy `PreSyntaxTheme`/`PrePathOverride`/`PreKeepDotPreOutOfGit` UserDefaults); migrated `AppEnvironmentStore.swift`, `SyntaxPreferences.swift` (with per-window theme palettes), `WorkspaceRegistry.swift` (`activeWindow`), `FileBuffer.swift` (live font, tab width, `insertTab` spaces vs tabs, soft wrap, per-buffer palette), `WorkspaceWindow.swift` (workspace settings loading/watching, per-window `keepsDotPreOutOfGit`, live `.pre/.gitignore` sync, `configurationProblems` banner), and `SettingsView.swift` (native 4-tab SwiftUI `Settings` scene: General, Editor, Environment, Agents; read-only workspace override badges & section; Open Global/Workspace Settings).

**Verification** — `scripts/test.sh --no-parallel`: 250 tests in 25 suites passed (7.910 s), including all 10 tests in `SettingsTests`. `scripts/build-app.sh` built and signed `build/Pre.app` (exit 0). Verified live in `build/Pre.app` with isolated `-PreSettingsPath /tmp/pre-step9-verify/global.json -PreSettingsDebug YES` across two open workspace windows (`ws-a/hello.swift`, `ws-b/other.swift`): (1) incrementing Tab Width (`4 -> 6`) in Settings › Editor updated `global.json` and immediately updated both windows; (2) writing JSONC `.pre/settings.json` in `ws-a` (`"editor.tabSize": 2`, `"[swift]": {"editor.fontSize": 16}`) updated only `ws-a`, left `ws-b` at `tabSize=6 font=13.0pt`, showed `Workspace: 2` badge in Editor (`build/screenshots/settings-editor.png`) and read-only overrides in General; (3) hand-editing `global.json` (`tabSize: 8, wordWrap: true`) live-reloaded both windows without relaunching (`ws-a` kept `tabSize=2` + picked up `wrap=true`, `ws-b` got `tabSize=8 wrap=true`); (4) breaking `global.json` displayed the syntax error in Settings and both windows while `ws-a` kept working, and partial valid+invalid JSON applied valid keys (`fontSize: 15`) while reporting bad/unknown keys; (5) toggling `workspace.keepPreOutOfGit` in `ws-a/.pre/settings.json` removed and restored `.pre/.gitignore`; (6) `Open Workspace Settings` opened `ws-a/.pre/settings.json` in `ws-a` and pressing Tab inserted 2 leading spaces. Quit Pre and verified exit (`pgrep -x Pre` empty).

**Needs human check** — Visual review of all four Settings tabs (`General`, `Editor`, `Environment`, `Agents`) in light and dark mode, custom font-family fallback, and soft-wrap resizing feel in narrow splits/popups.

**Note** — Use `-PreSettingsPath <path>` when driving automated tests against `build/Pre.app` to avoid touching the user's real `~/Library/Application Support/Pre/settings.json`.

**Next** — Step 10 (Command system and deterministic unified input); see Current state.


## Sidebar · Drag-to-sort persistent entries · 2026-11-23

**Request** — Commit the sidebar pin/unpin changes (`5f7ac80`), then allow drag-to-sort for persistent sidebar items.

**Changed** — `Sources/EditorCore/SidebarPins.swift`: added `order: [SmartEntry.ID]` to `SidebarPins` (`reorderPersistent(_:before:in:)`, `restoreOrderPosition(_:at:)`, updating `pin`/`unpin`/`rename`/`remove`/`prune`/`apply(to:)`) and `SidebarReorderTarget` (`resolve(draggedID:rows:pointerY:separatorY:)`). `Sources/EditorCore/MainAreaState.swift`: persisted optional `persistentOrder` in `MainAreaStore.File` with missing-path pruning and empty-save guard update. `Tests/EditorCoreTests/SidebarPinsTests.swift`: added 3 tests (11 total) covering persistent reordering across built-in/pinned/hidden entries, undone reference order restoration, `SidebarReorderTarget.resolve` slots/gaps/boundaries/no-ops, and `MainAreaStore` round-trip/pruning of `persistentOrder`. `Sources/Pre/WorkspaceWindow.swift`, `SidebarCloseUI.swift`: added `reorderPersistent(_:before:in:)`, persisted/restored `persistentOrder`, and preserved custom order index on reference-folder swipe-remove undo. `Sources/Pre/SwipeController.swift`: added isolated `ReorderState` (`draggedID`, `indicatorLocalY`), `beginRowDrag(entry:)` / `endRowDrag()`, and `reorderTarget(...)` resolving live `rowFrames` into overlay-local Y coordinates. `Sources/Pre/SmartEntrySidebar.swift`: added `SidebarReorderOverlay` (`NSDraggingDestination` active only while dragging a persistent sidebar row so clicks/hovers/swipes/main-area drops remain untouched, plus a 2 pt accent insertion bar with a 6 pt leading ring), returned `[.move, .copy]` from `EntryDragPointer` for persistent entries so in-sidebar drags show the move cursor while main-area drops keep `.copy`, and added `Move Up` / `Move Down` context-menu equivalents on persistent rows. `DESIGN.md` §2 & Open questions: documented persistent drag-to-sort and `Move Up` / `Move Down` equivalents.

**Verification** — `scripts/test.sh --no-parallel`: 240 tests in 24 suites passed (7.532 s), including all 11 tests in `SidebarPinsTests` (`scripts/test.sh --filter SidebarPinsTests` passed in 0.003 s). Built `build/Pre.app` (`scripts/build-app.sh`, exit 0) and verified in `midTask` (`-PreSwipeDebug YES`): (1) dragging `swift build` above `Changes` drew the accent insertion indicator cleanly centered between `swift-syntax` and `Changes` (`build/screenshots/persistent-drag-sort.png`), reordered the sidebar and `Go` menu immediately (`pre, swift-syntax, swift build, Changes, Fix parser, zsh`); (2) dragging `pre` to the bottom of the persistent section moved it to the end (`reorder folder:/Users/me/pre before end`); (3) dragging persistent `Changes` onto dynamic `Tokens.swift` and dragging dynamic `Tokens.swift` onto the persistent section caused no reorder; (4) dragging persistent `Changes` into the main area `(500, 300)` opened `View: Changes` without disturbing sidebar order; (5) right-clicking `swift build` › `Move Up` moved it to the top of both the sidebar and `Go` menu. Quit Pre and verified exit (`pgrep -x Pre` empty).

**Needs human check** — Drag-to-sort feel on a physical pointer/trackpad (sorting inside the persistent section vs. dragging out to split in the main area) and insertion indicator appearance in light mode.

**Note** — Uncommitted per standing rule ("commit only when the human asks"). `5f7ac80` holds the prior pin/unpin commit. (Note: parallel `scripts/test.sh` intermittently hung on an unrelated `GitIndexCommandTests` git subprocess; `scripts/test.sh --no-parallel` and `--filter SidebarPinsTests` both completed cleanly.)

**Next** — Step 9 (Settings); see Current state.

## Step 10 · Previous menu appearance at the centered width

**Request** — Retain the centered fixed-width layout and restore the previous suggestions-menu style.

**Changes** — `CommandResultsPopover.swift` presents the native table in a nonactivating rounded menu-material panel. The selected row uses the system accent and follows keyboard or pointer movement. `UnifiedInputBox.swift` provides the field width and updates the panel anchor on geometry changes.

**Verification** — `scripts/build-app.sh` passed. In the signed midTask fixture, ⌘K and then “lexer” produced the same screen x (798) and width (480 pt) for the field and panel. Filtering reduced the panel height from 296 to 80 pt. Inspected `build/screenshots/unified-input-menu-style.png`; exercised Down/Return, mouse selection of Settings and Esc. Quit Pre and verified exit.

**Next** — Begin Step 11 with Go to Line from the focused editor.

## Step 10 · Centered fixed-width command results

**Request** — Commit Step 10 first, then center the native chooser and give it a fixed width.

**Changed** — Commit `03531b3` records the previous native suggestions implementation. The follow-up uses an `NSPopover` anchored to the title field with an `NSTableView` in `Sources/Pre/CommandResultsPopover.swift`. The field and results share 480 points of content width with a narrow-window clamp. AppKit handles the popover placement; typing, arrow keys and Return continue through the field. Esc dismisses results before returning focus.

**Verification** — `scripts/build-app.sh` built and signed Pre. In the midTask fixture opened ⌘K and filtered to “lexer”; the field center and popover center were both at screen x = 1038. The AppKit window measured 510 points wide including its frame and kept that width as it shrank from 358 to 118 points tall. Visually inspected `build/screenshots/unified-input-centered.png`. Used Down/Return and clicked a Settings result, confirming the Settings popup opened.

**Next** — Begin Step 11 with Go to Line from the focused editor.

## Step 10 · Native ⌘K suggestions

**Request** — Make the ⌘K menu native.

**Changed** — `Sources/Pre/UnifiedInputBox.swift` supplies the existing ranked matches to AppKit through `NSTextSuggestionsDelegate`. AppKit sizes and presents the suggestions, tracks selection, and handles mouse and keyboard input. The coordinator updates the active query when background file indexing finishes.

**Verified** — `scripts/build-app.sh` built and signed the app. In the midTask fixture, ⌘K opened a native suggestions window. Typed `lexer` and inspected the screen-region capture in `build/screenshots/unified-input-native.png`, showing both results below the field. Tested Down/Return and opened Settings through `/settings` using Return and a pointer click. Quit Pre and verified exit.

**Note** — The first Esc dismisses the native suggestions and keeps the query editable. A second Esc clears the field and returns focus.

**Next** — Begin step 11 with Go to Line.

## Step 10 · Unified input sheet placement follow-up

**Request** — Correct the clipped search results and inspect the running app during implementation.

**Changed** — `Sources/Pre/TitlebarDragArea.swift` anchors the input and sheet at the top of the workspace. `Sources/Pre/UnifiedInputBox.swift` lays them out in a vertical stack, with a four-point gap and a viewport sized for whole 24-point rows. The sheet spans the main area with 12-point side margins.

**Verification** — Opened `build/Pre.app --args -PreSidebarFixture midTask` with ⌘K. A cropped capture showed the input above the window and only fragments of results visible. Ran `scripts/build-app.sh`, reopened the same fixture and visually inspected `scripts/capture-window.sh build/screenshots/unified-input-layout.png 0,0,1320,265`. The field and eight complete rows were visible. Typing `lexer` produced two whole rows and the field stayed in place. Quit Pre and verified exit.

**Next** — Begin step 11 with Go to Line from the focused editor.

## Step 10 · Commands and deterministic unified input · 2026-11-23

**Request** — Implement Step 10, aim for coverage of every applicable command and prepare the structure for future AFM integration. PLAN.md records this scope and defers AFM implementation to Step 16.

**Changes** — `Sources/EditorCore/CommandRegistry.swift` defines command descriptors, string IDs and concrete argument dictionaries, keybinding validation, Git availability, path ranking and creation checks. `Sources/Pre/CommandRouting.swift`, `WorkspaceCommands.swift`, `SmartEntrySidebar.swift` and `GitWorkspace.swift` route menu/entry/Git actions. `UnifiedMatches.swift` combines enabled native menu actions with bound file, branch and Git actions, smart entries and quick open. `UnifiedInputBox.swift` presents a scrollable sheet under the title field, with Up/Down, Return, mouse selection and Esc. A window-tail responder passes original printable key events into the field editor. Global Settings → General → Command Keybindings accepts edits on Return. JSON uses e.g. `"commands.keybindings": {"unifiedInput":"cmd+shift+j"}`. Empty string unbinds; Reset restores the default.

**Verification** — `scripts/test.sh --no-parallel` passed 257 tests in 26 suites. `scripts/build-app.sh` built and signed Pre. In a temporary Git repo and reference folder: typing from Home produced the complete word; ⌘K → /stage staged MapleNotes.txt; partial paths opened the main and reference files; Return created new-step10.txt; hiding Changes then choosing the sidebar match restored it. A settings file edit updated the Go menu shortcut to J and ⇧⌘J opened the box. A conflicting override displayed both command IDs. On the final bundle, /Stage Maple selected the per-file action and git status showed the file staged, with another untracked file untouched. Mouse selection opened a reference match; Esc cleared the field and returned AX focus to the editor. Typed editor text was saved to the scratch file. Quit Pre and checked process exit.

**Needs human check** — Confirm hardware dead keys and IME composition on Home and selectable read-only patches, and VoiceOver navigation.

**Note** — Registered app commands have editable bindings. Native/dynamic menu actions retain their menu routing. Operations that need a transient view selection, such as a specific diff hunk, still belong to that view. Step 16 can use the available command IDs and target arguments for a confirmed intent preview.

**Next** — Start step 11 with Go to Line and verify both its shortcut and its unified-input route against the focused editor.

## Step 9 · In-window Settings smart-entry popup & two-column layout · 2026-11-23

**Request** — Move Settings out of a separate macOS `Settings` scene into the main window as a popup by default (`⌘,` / `Pre › Settings…`) with a sidebar smart entry, two-column searchable layout, and room for Step 16 AFM3 visual setting proposals.

**Changed** — `PLAN.md` (Native behavior checklist + Step 9) and `DESIGN.md` (§6 Main area `**Settings.**`): updated design and plan to specify Settings as a dynamic in-window smart entry opened as a popup by default. `Sources/EditorCore/SmartEntry.swift`, `WindowFolders.swift`: added `SmartEntry.Kind.settings`, `SmartEntry.settingsID`, `SmartEntry.settings(pinned:)`, and `WindowFolders.isSettingsShown` (works with or without a main folder). `Tests/EditorCoreTests/SettingsTests.swift`: added `settingsSmartEntryLifecycle` covering Home/workspace visibility, pinning, left-swipe actions, sidebar close/undo with popup restoration, and `DefaultLocation`. `Sources/Pre/PreApp.swift`, `WorkspaceCommands.swift`, `WorkspaceRegistry.swift`: replaced the SwiftUI `Settings` scene with `SettingsCommands` (`CommandGroup(replacing: .appSettings)`, `⌘,`), routing to the focused/active window or opening a Home window with Settings when zero windows are open (`requestOpenSettingsOnNextWindow` / `consumePendingOpenSettings`). `Sources/Pre/SmartEntrySidebar.swift`, `MainArea.swift`, `WorkspaceWindow.swift`, `SettingsManager.swift`: mapped `.settings` to `"gearshape"` (has `.fill` variant), rendered `SettingsView(window:store:)` in `MainArea`, added `WorkspaceWindowModel.showSettings(focusKey:scope:)`, `settingsViewState` (`SettingsViewState`), `dismissSettingsPopupIfOpen()`, `.pre/main-area.json` restore support for docked/pinned Settings, and `SettingsManager.setWorkspace`/`resetWorkspace`/`revealWorkspaceSettingsInFinder` (dismissing the Settings popup before `Open JSON` opens the file). `Sources/Pre/PopupLayer.swift`: extracted shared `CardHeaderCapsule` / `CardHeaderCapsuleStyle` / `CardHeaderCapsuleDivider` from `FileModePicker` and added `SettingsHeaderControls` (standalone `FlatToolbarButtonStyle` `curlybraces` Open JSON and `folder` Reveal in Finder buttons to the left of the `Global | Workspace` scope toggle inside `CardHeaderCapsule`) directly in `EntryCardContent`'s card title bar next to Expand/Close. `Sources/Pre/SettingsView.swift`: removed the redundant top sub-bar and refactored into an adaptive two-column searchable native SwiftUI form (`≥ 500 pt`: 178 pt left search + category sidebar + active file footer, right grouped `Form` with `ScrollViewReader`; `< 500 pt`: compact top search + segmented category picker), direct `.pre/settings.json` editing (`Overridden` pill + `Reset`), `"Global only"` disabled controls with `"Edit in Global"` link in Workspace scope, and `settingRowHighlight(key:highlightedKey:)` hook for Step 16 AFM3 visual confirmation.

**Verification** — `scripts/test.sh --no-parallel`: 251 tests in 25 suites passed (8.166 s), including `settingsSmartEntryLifecycle`. `scripts/build-app.sh` built and signed `build/Pre.app` (exit 0). Verified live in `build/Pre.app` with isolated `-PreSettingsPath /tmp/pre-step9-popup/global.json`: (1) `⌘,` inside `ws-a` kept window count at 1, added the dynamic `Settings` sidebar entry, and opened Settings as a popup (`Expand Popup to View` enabled; `build/screenshots/settings-popup.png`); (2) switching to `Workspace` scope disabled `On-Device Model` (global-only), kept `Keep .pre/ out of Git` enabled, and decrementing `Tab Width` (`4 -> 2`) in `Editor` wrote `ws-a/.pre/settings.json` (`{ "editor.tabSize" : 2 }`) while leaving `global.json` at `4` and showing `Overridden` + `Reset` (`build/screenshots/settings-popup-v2.png`); (3) typing `"tab"` into `PreSettingsSearchField` filtered down to `Tab Width` (`foundTab=1`, `foundWrap=0`); (4) `⌘Return` expanded the popup into a docked view, and `Open JSON` opened `settings.json`; (5) closing all windows (`zeroWins=0`) and triggering `Pre › Settings…` opened a new Home window (`Pre`) with the Settings popup presented (`Expand Popup to View` enabled). Quit Pre and verified exit (`pgrep -x Pre` empty); removed `/tmp/pre-step9-popup`.

**Needs human check** — Visual review of the in-window Settings popup and docked split view in light and dark mode, narrow-split collapse (`< 500 pt`), scrolling feel across categories, and physical trackpad swipe-to-minimize / expand gestures on the Settings popup.

**Note** — Removed the redundant outer `ScrollView` around macOS `Form { ... }.formStyle(.grouped)` so the grouped form fills the card edge-to-edge without nested scroll views.

**Next** — Step 10 (Command system and deterministic unified input); see Current state.

## Popup opening · Remove flying row title · 2026-11-23

**Request** — The popup opening animation showed a third title (besides the list row and the popup header) that moved between them; remove it.

**Changed** — Removed `PopupRowLabel` (`Sources/Pre/PopupLayer.swift`) and its overlay in `Sources/Pre/MainAreaTree.swift`. It drew a sidebar-style copy of the source row that slid from the row to the card header while fading. The card header, which fades in with the card, is now the only moving title. `Popup.hasRowSource` is still set but no longer drives any rendering.

**Verified** — `swift build` and `scripts/build-app.sh` succeeded. Not captured mid-animation (motion is a human call).

**Needs human check** — Open a file popup from the explorer list and from the sidebar (swipe and Open as Popup): only the list row and the card header title should appear.

## Popup opening · Editor content clipped mid-zoom · 2026-11-23

**Request** — While a file popup zooms open, the editor text stopped partway across the card.

**Cause** — `CoreAnimationCardOpener` clipped by shrinking the NSView `clipView` frame to the scaled card size, while the full-size content inside was only scaled by a layer transform. AppKit doesn't see the transform, so the text view's visible rect was cut to the small frame in unscaled points. Only the leading `scale × width` of the editor was drawn.

**Changed** — `Sources/Pre/PopupLayer.swift`: `clipView` now stays at the full resting size. The rounded clip is a `maskLayer` (position, bounds and corner radius animated), and the content's offset is part of `contentScaleView`'s transform (translation plus scale, animated through `transform.translation.*` and `transform.scale.*`). `borderLayer` moves with the card's origin. Rule: never clip AppKit content that is scaled down on the GPU with an NSView frame; use a layer mask.

**Verified** — `swift build`, `scripts/build-app.sh`. Ran `open build/Pre.app --args -PreSidebarFixture midTask -PreAnimationScale 8`, selected GitColors.swift with a CGEvent click, chose Workspace → Open as Popup, and ran `screencapture -R` 0.5 s later (`build/screenshots/popup-open-mid3.png`). Mid-zoom, the card was still overlapping the sidebar, and the editor lines ran to its right edge. Quit Pre and verified exit.

**Note** — Seen in both captures and not changed: the first column of editor text ("p" of `public`) sits under the card's left edge mid-zoom. The row's help tooltip can also show over the card.

**Needs human check** — Swipe-open a file popup at normal speed and confirm the text fills the card throughout, and that pane opening still looks right.

## Editor line numbers · 2026-11-23

**Request** — Add line numbers to the code editor, optional and on by default.

**Changed** — The existing `editor.lineNumbers` setting (default on, language-scoped, Settings toggle) now drives a gutter. `Sources/EditorCore/LineIndex.swift` holds UTF-16 line starts (`\n`, `\r\n`, lone `\r`) and updates in place per edit. `Sources/Pre/LineNumberGutter.swift` adds `EditorContainer` (gutter beside the scroll view, what `TextEditorView` now hosts via `FileBuffer.editorView`) and `LineNumberGutter` (numbers the first fragment of each line on the text baseline, current line in label color, width follows digit count). `FileBuffer` updates the index in `didProcessEditing` and redraws on selection change. An `NSRulerView` was tried first and dropped (overlay/inset quirk, see the native-editor skill, text-saving-disk). This also removed the first-column clip that showed `ublic` for `public`.

**Verified** — `scripts/test.sh --no-parallel`: 261 tests passed (new `LineIndexTests`, including 500 random edits checked against a rebuild). `scripts/build-app.sh`; opened this worktree with ⌘O and FileBuffer.swift with ⌘K: numbers 1–17 aligned with their lines and line 1 highlighted. After a scroll-wheel event, line 32 showed `case inSync`, matching the file. Return inserted a line, everything below renumbered and the current line (34) was highlighted; ⌘Z restored it, and the file on disk stayed unchanged. Writing `{"editor.lineNumbers": false}` to `.pre/settings.json` hid the gutter live; deleting the file brought it back. Quit Pre and verified exit.

**Needs human check** — Gutter with word wrap on, in a popup during the zoom open, light mode, very large files (typing latency), and with a disk banner shown.

**Next** — Begin step 11 with Go to Line (the line index can back it).

## Step 11 · Editor essentials · 2026-11-23

**Request** — Proceed with PLAN.md step 11 (editor essentials: go to line, toggle comment, indent/outdent, auto-indent, indentation detection, line-number gutter, soft-wrap toggle, matching-bracket highlight, and Back/Forward across files).

**Shortcuts chosen (all registered in `CommandRegistry`, user-overridable)**
- Go to Line: `⌘L` (`cmd+l`, also `:line[:col]` in `⌘K` unified input; `Go › Go to Line…`)
- Toggle Comment: `⌘/` (`cmd+/`, `Edit › Toggle Comment`)
- Indent / Outdent: `⌘]` / `⌘[` (`cmd+]` / `cmd+[`, `Edit › Indent` / `Edit › Outdent`; also `Tab` / `⇧Tab` on multi-line selections)
- Toggle Word Wrap: `⌃⌘W` (`cmd+ctrl+w`, `View › Toggle Word Wrap`, per-buffer override cleared when `editor.wordWrap` setting changes)
- Previous / Next Cursor Position: `⌃⌘←` / `⌃⌘→` (`cmd+ctrl+left` / `cmd+ctrl+right`, `Go › Previous Cursor Position` / `Go › Next Cursor Position`; distinct from the pane header's Back/Forward view-history arrows)

**Gutter & TextKit 1 approach**
- TextKit 1 (`NSLayoutManager` with `allowsNonContiguousLayout = true`) paired with `EditorContainer` + side-by-side `LineNumberGutter` (`Sources/Pre/LineNumberGutter.swift`) backed by incremental UTF-16 `LineIndex`.
- `applyWordWrap` lays out only `textView.visibleRect` (`ensureLayout(forBoundingRect:in:)`) instead of full-container layout, and `EditorContainer` syncs wrapped text view width on layout and `NSView.frameDidChangeNotification` of `scrollView.contentView`.
- Matching-bracket highlights apply display-only `.backgroundColor` temporary attributes (`controlAccentColor` at 24% alpha) outside `textStorage(_:didProcessEditing:...)` (updated in `textViewDidChangeSelection` and `textDidChange`) so undo, selection, and marked text stay untouched.

**Changed**
- `Sources/EditorCore/LineIndex.swift`: added `lineAndColumn(at:)`, `contentRange(forLine:in:)`, and `offset(line:column:in:)`.
- `Sources/EditorCore/SyntaxLanguage.swift`: added `CommentTokens` (`line`, `block`) and `SyntaxLanguage.commentTokens` (reads language definition tokens for `.code`, returns `<!-- -->` for `.markup`/`.markdown`, `nil` for `.diff`).
- `Sources/EditorCore/EditorEditing.swift` (new): `GoToLineTarget.parse`, `IndentationStyle` + `IndentationStyle.detect(in:fallback:maxLines:)`, `TextEdit`, `EditorEditing.toggleComment` (line & block), `indent`, `outdent`, `autoIndentNewline`, `BracketMatch`, and `BracketMatcher.match`.
- `Sources/EditorCore/NavigationHistory.swift` (new): `NavigationLocation` and `NavigationHistory` (coalesces same-file cursor moves within 10 lines unless `forceNew`, records file switches and distant jumps, skips deleted/unreadable locations, tracks renames).
- `Sources/EditorCore/CommandRegistry.swift` & `Sources/Pre/CommandRouting.swift`: added `goToLine`, `toggleComment`, `indent`, `outdent`, `toggleWordWrap`; renamed cursor navigation to `previousCursorPosition`/`nextCursorPosition` (`Previous Cursor Position` / `Next Cursor Position`, `cmd+ctrl+left`/`cmd+ctrl+right`); added named arrow keys (`left`, `right`, `up`, `down`).
- `Sources/EditorCore/SettingsSchema.swift` & `Sources/EditorCore/SettingsStore.swift`: added language-scoped `editor.detectIndentation` (`Bool`, default `true`) and wired into `EditorSettings`.
- `Sources/Pre/LineNumberGutter.swift`: synced wrapped text view width on container resize and clip-view frame change.
- `Sources/Pre/FileBuffer.swift`: added indentation detection (`detectedIndentation`, `indentation`), per-buffer `wordWrapOverride` + `toggleWordWrap()`, non-contiguous layout + visible-rect wrap layout, `goToLine(_:column:)` with deferred `pendingJump` completed on `EditorTextView.viewDidMoveToWindow()` so cross-file menu jumps reliably scroll and focus, `toggleComment()`, `indent()`, `outdent()`, atomic `applyEdit(_:actionName:)`, matching-bracket temporary attribute highlights, `selectionChanged` / `becomeFirstResponder()` navigation reporting, and `EditorTextView` `insertTab` / `insertBacktab` / `insertNewline`.
- `Sources/Pre/WorkspaceWindow.swift`, `WorkspaceCommands.swift`, `PreApp.swift`: wired `navigationHistory`, `activeEditorBuffer`, `beginGoToLine()`, `goToLine(_:in:)`, `goToPreviousCursorPosition()`, `goToNextCursorPosition()`, `jump(to:)`, `GoCommands` (`Previous Cursor Position`, `Next Cursor Position`, `Go to Line…`), and `EditorCommands` (`Edit › Toggle Comment`, `Indent`, `Outdent`; `View › Toggle Word Wrap`).
- `Sources/Pre/UnifiedMatches.swift` & `UnifiedInputBox.swift`: added `:` prefix Go to Line matching (`:line` / `:line:col`) and caret-at-end prefill focus (`focus(prefill:)`).
- `Tests/EditorCoreTests/EditorEditingTests.swift` (new): 14 tests covering Go to Line parsing/offsets, line & block comment toggling across languages, indentation detection (spaces/tabs/mixed/empty fallback), single/multi-line indent & outdent with atomic `UndoManager` undo, auto-indent on Return (including `{|}` split), nested bracket matching, `NavigationHistory`, `editor.detectIndentation`, and Step 11 `CommandRegistry` shortcuts.

**Verification & performance**
- `scripts/test.sh --no-parallel`: **275 tests in 28 suites passed** (8.279 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app` against a scratch workspace (`sample.swift`, `two_space.js`, `tabs.go`, `styles.css`, `large.swift` 50,000 lines / 2.14 MB):
  - Go to Line via `⌘L`, `Go › Go to Line…`, and `⌘K` `:line[:col]`: jumped to exact lines/columns with `focused=true`.
  - Toggle Comment via `⌘/` and `Edit › Toggle Comment`: toggled `// ` preserving indentation in Swift and `/* … */` in CSS.
  - Indent/Outdent via `⌘]`/`⌘[` and `Edit › Indent`/`Outdent`: indented single and multi-line selections and reverted atomically with one `⌘Z`.
  - Indentation detection & auto-indent on Return: `two_space.js` detected 2 spaces (Return after `{` inserted 4 spaces; `⌘]` added 2 spaces); `tabs.go` detected tabs (Return after `{` inserted `		`; `⌘]` added `	`).
  - Previous/Next Cursor Position across files (`⌃⌘←`/`⌃⌘→` and `Go › Previous Cursor Position`/`Go › Next Cursor Position`): navigated `tabs.go` → `two_space.js` → `sample.swift` (exact line 40) → `two_space.js` → `tabs.go` with `focused=true` at every step.
  - Matching-bracket highlight: cropped capture of `sample.swift` at line `3:13` confirmed accent-tinted background on both `(` and matching `)` alongside syntax colors.
  - **50,000-line Swift file (`large.swift`, 2,145,813 chars) with line numbers + soft wrap on**: open ~49 ms (above script delays), toggle word wrap ON (`⌃⌘W`, width `1292 → 712 → 1292`) ~13 ms, Go to Line 25,000 ~39 ms, typing 20 characters at line 25,000 took **16 ms total (~0.8 ms/keystroke)**.
- Quit Pre and verified clean exit (`pgrep -x Pre` empty); removed scratch files.

**Needs human check** — See Current state (matching-bracket highlight contrast in light/dark mode; physical keyboard & IME feel on Return/Tab/Shift-Tab; Back/Forward shortcut ergonomics vs. pane history buttons).

**Note** — Uncommitted per standing rule ("commit only when the human asks"). Built-in special grammars (`.markup`, `.markdown`, `.diff`) expose `commentTokens` via `SyntaxLanguage.commentTokens` rather than adding rules to their `LanguageDefinition` JSON, keeping `SyntaxLanguageTests.everyBuiltInSurvivesJSONRoundTrip` intact.

**Next** — Begin PLAN.md step 11b (Layout persistence and file operations); see Current state.

## Step 11b · Layout persistence and file operations · 2026-11-23

**Request** — Proceed with PLAN.md step 11b (save split proportions and open views in `.pre/main-area.json` and restore cleanly when files are gone; add New File, New Folder, Rename, Duplicate, Move to Trash, and Reveal in Finder with Finder-style undo and live rename tracking on open buffers and smart entries).

**Layout file format (`.pre/main-area.json`, version 1) & missing-file fallback**
- **Format**: backwards-compatible v1 JSON with `version: 1`, `recentFiles: [String]`, `state: { layout: { root, focusedView, nextViewID, histories, fractions? }, memory: { records } }`, `hidden`, `pinned`, `unpinned`, `persistentOrder`.
- **Split proportions**: `state.layout.fractions` is an optional dictionary (`[String: Double]`, omitted when all splits are default 0.5) keyed by `SplitGeometry.Divider.ID.key` (`"<oldestFirstViewID>:<oldestSecondViewID>"`, e.g. `"1:2": 0.66`). Kept outside `Node.split` so dragging dividers does not animate per frame through `MainAreaTree`'s `.animation(..., value: model.layout.root)`. When an inner split collapses (on close or missing-file prune), surviving ancestor splits migrate their saved proportion to the new divider ID.
- **Missing-file fallback**: `MainAreaStore.load` checks disk existence and type (`file:` requires non-directory or package; `folder:` requires directory) on `root`, `memory`, `histories`, and `recentFiles`. A missing file leaf collapses its immediate split and promotes the sibling while preserving outer split proportions; if all open views are gone, `WorkspaceWindowModel.open(main:)` falls back cleanly to the main folder explorer. Git entries (`persistent.changes`, `git-commit/...`, `git-diff/...`) are retained during synchronous restore and pruned by `pruneUnavailableGitEntries()` only if async `refreshGit()` confirms the folder is not a Git repository.

**Changed**
- `Sources/EditorCore/SplitGeometry.swift`: made `SplitGeometry.Divider.ID` public `Codable` with `first`, `second`, `key`, `init?(key:)`; exposed `MainAreaLayout.Node.oldestView` (internal) and `dividerIDs`.
- `Sources/EditorCore/MainAreaLayout.swift`: added persisted `fractions`, `splitFractions`/`splitFractionsCGFloat`, `splitFraction(for:)`, `setSplitFraction(_:for:)`, `resetSplitFraction(for:)`, `pruneHistories(keeping:)`, and outer-fraction migration in `removing(...)`.
- `Sources/EditorCore/MainAreaState.swift`: added `setSplitFraction`/`resetSplitFraction`, history pruning in `prune(keeping:)`, and file-vs-directory type checks in `MainAreaStore.exists(_:fileManager:)` (applied to `recentFiles` too).
- `Sources/EditorCore/SidebarClose.swift`: added `rename(entry:to:renamedEntry:)` and `remove(_:)`.
- `Sources/EditorCore/CommandRegistry.swift` & `Sources/Pre/CommandRouting.swift`: added `newFile` (`cmd+opt+n`), `newFolder` (`cmd+shift+n`), `renameFile`, `duplicateFile`, `moveToTrash`, `revealInFinder` (with structured `arguments` metadata and `"delete"` key support).
- `Sources/EditorCore/FileOperations.swift` (new): `FileOperationError`, `FileOperationRecord`, `FileOperationRedo`, `FileOperationSync`, `FileOperationUndoStack`, and `FileOperations` (`validateName`, `renameSelectionRange`, Finder-style `duplicateURL`, `createFile`, `createFolder`, case-only-safe `rename`, `duplicate`, `moveToTrash`, `restoreFromTrash`, lossless `applyUndo`/`applyRedo`, `renameChanges`, `folderRefresh`).
- `Sources/Pre/FileOperationsUI.swift` (new): target resolution, `NSAlert` + `StemSelectingTextField` sheets (pre-selecting filename stem before extension on Rename), unsaved-buffer Trash warning, immediate editor focus on New File & Rename, and window undo/redo coordination (`windowUndoTitle`/`windowRedoTitle`/`performWindowUndo`/`performWindowRedo`) interleaving file operations and sidebar close by sequence without touching `NSTextView` undo.
- `Sources/Pre/MainAreaTree.swift`: removed ephemeral `DividerSizes`; reads persisted `model.layout.splitFractionsCGFloat`, updates live on drag `.onChanged` (`persist: false`), and saves on `.onEnded` / accessibility adjustment (`persist: true`).
- `Sources/Pre/WorkspaceWindow.swift`, `PopupLayer.swift`, `MainArea.swift`: wired `fileOperationUndo`, `setSplitFraction`, `mainAreaContentID(for:fileModeOverride:)` (keying open file editors by `ObjectIdentifier(buffer)` to eliminate cross-fade teardown/focus loss on rename), non-caching missing-file `FileBuffer` guard, safe `followRenames` (buffers re-keyed first, never overwriting an already-moved healthy buffer), `applyLocalRename`, `removeItemsAtOrUnder`, `pruneUnavailableGitEntries`, window-scoped explorer `⌘⌫` local `.keyDown` monitor (never intercepting `NSTextView`), and `New File`/`New Folder` explorer header buttons.
- `Sources/Pre/FileExplorer.swift`, `SmartEntrySidebar.swift`, `WorkspaceCommands.swift`, `UnifiedMatches.swift`, `SidebarCloseUI.swift`, `GitWorkspace.swift`, `SwipeController.swift`: wired explorer/sidebar context menus, File menu & `⌘K` entries, Edit Undo/Redo delegation, quick-create routing, and popup rename metadata sync.
- `Tests/EditorCoreTests/`: added `FileOperationsTests.swift` (9 tests) and extended `MainAreaStateTests.swift` and `CommandRegistryTests.swift`.
- `.agents/skills/native-editor/references/`: folded the rename-transition buffer identity rule into `text-saving-disk.md` and the SwiftUI `List` `⌘⌫` monitor rule into `windows-and-explorer.md`.

**Verification**
- `scripts/test.sh --no-parallel`: **287 tests in 29 suites passed** (7.993 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app` against a scratch workspace (`/tmp/pre-step11b-test`):
  - **Split proportions & restore**: opened 3-pane split (`a.swift` | `b.swift` / `c.swift`), dragged both dividers to `0.661` / `0.340`, verified `.pre/main-area.json` saved `fractions: { "1:2": 0.6609..., "2:3": 0.3402... }`; quit and reopened -> pixel-for-pixel identical divider frames (`x=795`, `y=325`, widths `521`/`251`, heights `234`/`496`).
  - **Missing-file fallback**: quit with `-NSQuitAlwaysKeepsWindows YES`, deleted `b.swift`, relaunched -> restored window automatically, collapsed `b.swift` cleanly to `c.swift`, preserved outer divider at `x=795`; deleted `a.swift` and `c.swift`, relaunched -> fell back cleanly to main folder explorer with pruned Back/Forward history.
  - **New Folder & New File**: explorer header `New Folder` created `utils` and selected it; `⌥⌘N` targeted `pre-step11b-test/utils`, created `fresh.swift`, opened and immediately focused the editor (`focused=true`).
  - **Rename open unsaved file & keep editing**: typed `"// unsaved edit 1
"` (0 bytes on disk), ran `File › Rename…` (stem pre-selected: `fresh.swift` -> `renamed.swift`), waited 0.8 s past FSEvents -> header updated to `renamed.swift`, zero error/deleted banner, editor stayed `focused=true` with `"// unsaved edit 1
"`; typed `"// edit 2 after rename
"` + `⌘S` -> saved 41 bytes to `renamed.swift`, `fresh.swift` not recreated.
  - **Duplicate, Move to Trash, Undo & Redo**: `File › Duplicate` created `renamed copy.swift` (41 bytes); `File › Move to Trash` trashed it and set Edit menu to `Undo Move “renamed copy.swift” to Trash`; `⌘Z` restored it with intact 41 bytes (`Redo Move “renamed copy.swift” to Trash`); `⇧⌘Z` re-trashed it cleanly.
  - **Explorer `⌘⌫`, context menus, `⌘K`, Reveal in Finder**: verified `⌘⌫` in focused explorer trashed `a.swift` (`Undo Move “a.swift” to Trash`) and `⌘Z` restored it, while `⌘⌫` in a focused editor deleted to beginning of line without trashing the file; verified explorer header buttons (`build/screenshots/step11b-explorer-header.png` inspected once), explorer & sidebar context menus, `⌘K` matches, and `File › Reveal in Finder` enabled state.
- Quit Pre (`pgrep -x Pre` empty) and removed scratch workspace/Trash test files.

**Needs human check** — See Current state (`NSAlert` sheet feel and light-mode appearance for New File / New Folder / Rename / unsaved Trash confirmation; Reveal in Finder; explorer header buttons in light mode; `⌘Z`/`⇧⌘Z` ergonomics across text, file ops, and sidebar close).

**Note** — Uncommitted per standing rule ("commit only when the human asks"). Caught and fixed a real live-test race where SwiftUI's outgoing `.id(entry?.id).transition(.opacity)` view re-evaluated `buffer(for: oldURL)` right after a local rename, planting a missing-file failure that FSEvents then moved over the live unsaved buffer; resolved by keying `MainArea` file editors on `ObjectIdentifier(buffer)`, never caching missing-file failures, and guarding `followRenames` against overwriting healthy buffers.

**Next** — Begin PLAN.md step 12 (Find in files); see Current state.

## Step 12 · Find in files · 2026-11-24

**Request** — Proceed with PLAN.md step 12 (Find in files), with `⇧⌘F` opening a popup smart entry like Settings.

**Search approach, performance, and Step 16 AFM3 hook format**
- **Discovery & ignore rules**: Searches `[SearchRoot]` (main folder + reference folders). Always excludes `.git`, `.pre`, and `.DS_Store`. When `respectGitignore` is enabled, uses `git -C <root> ls-files -z --cached --others --exclude-standard` via `ProcessRunner.shared.run` (cancelled automatically with the search task); falls back to a filtered `FileManager` directory walk with a lightweight nested `.gitignore` parser (comments, `!` negation, trailing `/`, anchored paths) for non-Git folders or when `git` is unavailable.
- **Decoding & safety**: Reuses Step 3 encoding detection via `TextFile.decodeForSearch(_:)` (UTF-32/UTF-16/UTF-8 BOMs, `memchr` zero-byte check + strict UTF-8 validation, BOM-less UTF-16 LE/BE heuristic), skipping binary/unsupported files and files over `maxFileSizeBytes` (default 2 MiB) without SHA-256 or round-trip re-encode overhead. Searches in-memory `dirtyBufferTexts` for unsaved open buffers so live edits match before saving.
- **Matching & streaming**: Bounded `TaskGroup` worker pool (`min(cores, 8)`) with whole-file `NSString`/`NSRegularExpression` prefilter before line splitting (exact `LineIndex` `
`/`
`/`
` line numbers and 1-based UTF-16 columns). Streams `SearchStreamEvent` through `AsyncStream`; UI flushes the first matching file immediately and batches subsequent results every 16 files / 32 ms, cancelling prior runs immediately on query or filter edits.
- **Performance (release `build/Pre.app`, `-PreFindDebug YES`)**:
  - This repo (`pre`, 158 files, query `WorkspaceSearchEngine` / `searchText`): **16.3–21.8 ms** to first result, **24.0–32.4 ms** total (0 binary/large skipped).
  - Scratch large Git repo (2,000 Swift files / ~200,000 lines + 300 gitignored files + 1 binary PNG + 1 3 MB file, query `needle_match`): **33.4 ms** to first result, **89.1 ms** total (2,003 scanned, 80 files / 80 matches, 300 gitignored excluded, `binSkip=1`, `largeSkip=1`).
- **Step 16 AFM3 result format**: `SearchQueryProposal` (`question`, editable `proposedQuery`, `explanation`), `SearchModelContext` / `SearchModelFileSummary` (bounded per-file summaries: `key`, `relativePath`, `rootLabel`, `matchCount`, up to 5 matched `sampleLines` capped at 120 chars each — never whole files), and `SearchModelReordering` (`orderedKeys`, `reasons`; `apply(to:)` strictly reorders existing results without inventing files).

**Changed**
- `Sources/EditorCore/TextFile.swift`: added `TextFile.decodeForSearch(_:)`.
- `Sources/EditorCore/SmartEntry.swift` & `Sources/EditorCore/WindowFolders.swift`: added `.find` (`SmartEntry.findID`, `SmartEntry.find(pinned:badge:)`) and `WindowFolders.isFindShown`.
- `Sources/EditorCore/CommandRegistry.swift`: added `.findInFiles` (`"Find in Files…"`, `"Edit"`, `"cmd+shift+f"`, `arguments: ["query"]`).
- `Sources/EditorCore/WorkspaceSearch.swift` (new): `SearchRoot`, `SearchQuery`, `SearchMatch`, `SearchFileResult`, `SearchSummary`, `SearchError`, `SearchStreamEvent`, `GlobMatcher`, `GitIgnoreFilter`, `WorkspaceSearchEngine`, and Step 16 AFM3 hooks (`SearchQueryProposal`, `SearchModelFileSummary`, `SearchModelContext`, `SearchModelReordering`).
- `Sources/Pre/FindInFilesView.swift` (new): `SearchOpenPlacement`, `WorkspaceFindState`, `FindHeaderControls`, `FindInFilesView`, and `FindSearchField` (`NSTextField` with focus/select-all, `Esc`, `↑`/`↓`, `Return`, and `⌥Return` via `insertNewlineIgnoringFieldEditor:`).
- `Sources/Pre/FileBuffer.swift`: extended `goToLine(_:column:selectionLength:showFindIndicator:)` with `PendingJump` and native `NSTextView.showFindIndicator(for:)`, plus `selectedSingleLineText` for `⇧⌘F` prefill.
- `Sources/Pre/WorkspaceWindow.swift`, `MainArea.swift`, `PopupLayer.swift`, `SmartEntrySidebar.swift`, `WorkspaceCommands.swift`: wired `findViewState`, `showFindInFiles(query:)`, `openSearchMatch(_:match:placement:)`, `focusedLayoutEditorBuffer`, `searchRoots`, `dirtyBufferTexts`, `magnifyingglass.circle` symbol, header status/refresh controls, `Edit › Find › Find in Files…`, and `.pre/main-area.json` restore support for docked/pinned Find.
- `Tests/EditorCoreTests/WorkspaceSearchTests.swift` (new): 11 tests covering literal/case/whole-word/regex, invalid regex, globs & brace expansion, Git repo `.gitignore` + `.git`/`.pre` exclusion, non-Git filtered walk + negation, binary/large skips, Step 3 encodings, multi-root + unsaved buffer overrides, long-line preview windowing, stream cancellation, Step 16 AFM3 hooks, and `CommandRegistry`/`WindowFolders` wiring.
- `.agents/skills/native-editor/references/text-saving-disk.md`: noted `NSTextField` `insertNewlineIgnoringFieldEditor:` for `⌥Return` and `NSTextView.showFindIndicator(for:)`.

**Verification**
- `scripts/test.sh --no-parallel`: **298 tests in 30 suites passed** (8.209 s; 11 new `WorkspaceSearchTests` in 0.061 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app`:
  - `Edit › Find › Find in Files…` (`⇧⌘F`) opens Find as a popup centered over the editor with the query field focused; inspected cropped capture `build/screenshots/step12-find-popup.png` once.
  - Searched this repo and a 2,000-file scratch Git repo (timings above); refined query mid-stream (`search` → `searchText`) confirming cancellation with no stale results.
  - Opened matches in default location (`Return`), as a popup (`Open Match as Popup` AX button and `⌥Return`), and in a split beside an expanded Find view (`⌘Return` then `Open Match to the Right`, 2 `Close View` panes), and returned via `⌃⌘←` (Back).
  - Toggled Regex (`.*`) and File Filters (`Include`/`Exclude`/`.gitignore`), then quit Pre cleanly (`pgrep -x Pre` empty) and removed scratch files.

**Needs human check** — See Current state (Find popup/split light & dark visual polish, match highlight contrast, `showFindIndicator` animation, and keyboard ergonomics).

**Note** — Uncommitted per standing rule ("commit only when the human asks").

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 follow-up · Configurable default popup open & popup cursor fix · 2026-11-24

**Request** — Commit Step 12 (`57225f7`), make Find result default open mode strictly configurable with `Popup` default (noting possible adaptive/AFM3 handling in `PLAN.md`), and fix cursor flashing to I-beam on thin line gaps over a popup.

**Changed**
- `Sources/EditorCore/SettingsSchema.swift` & `Sources/Pre/SettingsView.swift`: added `FindResultOpenMode` (`popup`, `mainArea`, `split`) and `SettingKey.findOpenResultIn` (`find.openResultIn`, default `"popup"`, scope `.workspace`, rendered under General › Workspace as "Open Find Results In").
- `Sources/Pre/WorkspaceWindow.swift` & `Sources/Pre/FindInFilesView.swift`: updated `openSearchMatch` to resolve `.configuredDefault` strictly through `findResultOpenMode` (focusing already-open main-area panes in place rather than pulling them out of splits), flipped match-row quick-open icons (`rectangle`, `rectangle.center.inset.filled`, `rectangle.split.2x1`), `⌥`/`⌘` modifiers, context menus, and empty-state hints symmetrically, and gated `FindSearchField` auto-focus on `canAutoFocus` so `CoreAnimationCardOpener`'s temporary clone cannot steal focus during popup open handoff.
- `Sources/Pre/FileBuffer.swift`, `MainArea.swift`, `PopupLayer.swift`, `MainAreaTree.swift`: threaded `isOccluded` into `FillView` (returning `nil` from `hitTest(_:)` and resetting stale I-beam when occluded) and `EditorTextView.target(at:)`, plus `.allowsHitTesting(allowDividerHits)` on split dividers, preventing background editors and split dividers from flashing edit/resize cursors through thin SwiftUI gaps on floating popups.
- `PLAN.md`: documented `find.openResultIn` in Step 12 and added a Step 16 note to revisit adaptive/AFM3 result open placement.
- `Tests/EditorCoreTests/SettingsTests.swift`: added `findOpenResultInSetting` covering default, global/workspace layering, and invalid-value fallback.

**Verification**
- `scripts/test.sh --no-parallel`: **299 tests in 30 suites passed** (8.120 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app` (`-PreSettingsPath /tmp/pre-find-settings-test.json`):
  - `Edit › Find › Find in Files…` cleanly focuses `FindSearchField` after CA popup handoff; default (`popup`) shows `["Open Match in Main Area", "Open Match to the Right"]` and `Return` opens the match as a popup (`Popup: HANDOFF.md`) leaving the background pane untouched.
  - Updating `find.openResultIn` to `"mainArea"` live switches quick-open buttons to `["Open Match as Popup", "Open Match to the Right"]` and `Return` opens directly in the main area (`View: HANDOFF.md`).
  - `Pre › Settings…` shows `"Open Find Results In"` under General › Workspace.
  - Quit Pre cleanly (`pgrep -x Pre` empty) and removed temporary settings file.

**Needs human check** — Confirm cursor never flashes to I-beam while sweeping the pointer across thin gaps on Find/Settings popups over an open code editor, and evaluate strict `find.openResultIn` default feel.

**Note** — Uncommitted per standing rule; Step 12 baseline is committed at `57225f7`.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 follow-up (2) · Architectural popup cursor occlusion shield · 2026-11-24

**Request** — Popup cursor flashing to edit (`NSCursor.iBeam`) still occurred on thin gaps; solve the recurring popup cursor issue once and for all.

**Root cause**
- A 1px vertical `NSCursor.currentSystem` probe over `Popup: Find` above `FileBuffer.swift` reproduced 25+ single-pixel `IBEAM` flashes across the popup (including inside the popup header).
- `EditorTextView` called `super.mouseMoved(with:)` unconditionally and `super.cursorUpdate(with:)` for `NSTextView`'s own internal tracking areas (`event.trackingArea !== pointerArea`), causing AppKit's `NSTextView` to set `NSCursor.iBeam` behind the popup at every line/tracking boundary; `NSScrollView` also registered `documentCursor` cursor rects, and `.textSelection(.enabled)` in Git diffs/Settings created SwiftUI selectable-text cursor rects behind popups.

**Changed**
- `Sources/Pre/PopupCursorShield.swift` (new): introduced `@Environment(\.isOccludedByPopup)`, `PopupOccludableView` + `NSView.isInsideOccludedPopupRegion`, `PopupEventOcclusionGuard` (window-scoped local `NSEvent` monitor for `[.cursorUpdate, .mouseEntered, .mouseExited]` dropping events for occluded `PopupOccludableView` subtrees plus a z-order `hitTest` guard for `.cursorUpdate`/`.mouseEntered` so even future third-party `NSView`s cannot bleed cursors, while avoiding `.mouseMoved` where `event.trackingArea` throws `NSInternalInconsistencyException`), and `.popupSafeTextSelection()`.
- `Sources/Pre/FileBuffer.swift`: added `EditorScrollView` (`resetCursorRects()`/`cursorUpdate(with:)` no-ops, `documentCursor = nil`), guarded `EditorTextView`'s `cursorUpdate`/`mouseEntered`/`mouseMoved`/`mouseExited` on `!isInsideOccludedPopupRegion` and `target(at:) == .this`, and made `FillView` read `@Environment(\.isOccludedByPopup)` and conform to `PopupOccludableView`.
- `Sources/Pre/FindInFilesView.swift`: added `OccludableTextField: NSTextField, PopupOccludableView` reading `@Environment(\.isOccludedByPopup)`.
- `Sources/Pre/MainAreaTree.swift`, `PopupLayer.swift`, `MainArea.swift`: mounted `PopupEventOcclusionGuard`, set `.environment(\.isOccludedByPopup, ...)` on background `ViewLeaf`s and `CoreAnimationCardOpener`'s clone, and removed redundant manual `isOccluded` parameter plumbing.
- `Sources/Pre/GitWorkspace.swift`, `SettingsView.swift`, `WorkspaceWindow.swift`: replaced all 13 bare `.textSelection(.enabled)` modifiers with `.popupSafeTextSelection()`.
- `.agents/skills/native-editor/references/splits-and-drag.md`: documented the 4-layer `PopupCursorShield` pattern (for Step 13 `SwiftTerm`, Step 17 `Chat`, and future main-area views) and the `.mouseMoved` `event.trackingArea` pitfall.

**Verification**
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly with zero new warnings.
- Live `NSCursor.currentSystem` probes in signed `build/Pre.app` over `FileBuffer.swift`:
  - `Popup: Find` (1px vertical sweep `y=0...560`): `y=1...57: arrow` (header), `y=58...72: IBEAM` (`FindSearchField`), `y=73...560: arrow` (**0** stray `IBEAM` flashes, down from 25+).
  - `Popup: PopupCursorShield.swift` (File popup): header `arrow`, editor body `IBEAM`, return to header `arrow`, dimmed backdrop `arrow`.
  - After `Esc`: background `FileBuffer.swift` editor body returns `IBEAM`.
  - Quit Pre cleanly (`pgrep -x Pre` empty).

**Needs human check** — Sweep the pointer across Find, Settings, and File popups over an open editor and Git diff to confirm the cursor feels completely rock-solid with zero flashes.

**Note** — Uncommitted per standing rule; Step 12 baseline is committed at `57225f7`.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); make the `SwiftTerm` container conform to `PopupOccludableView` and read `@Environment(\.isOccludedByPopup)` from day one.

## Step 12 follow-up (3) · Contextual `automatic` default for `find.openResultIn` · 2026-11-24

**Request** — Commit the verified popup cursor occlusion fix (`084808d`), and add `automatic` as the default for `find.openResultIn` (open matches in the main area when Find is a popup, and as a popup when Find is a docked view).

**Changed**
- `Sources/EditorCore/SettingsSchema.swift`: added `FindResultOpenMode.automatic` + `FindResultOpenMode.resolved(findIsPopup:)` and updated `SettingKey.findOpenResultIn` to default to `"automatic"` (`["automatic", "popup", "mainArea", "split"]`).
- `Sources/Pre/WorkspaceWindow.swift`: added `isFindPresentedAsPopup` (`area.popup?.entry == SmartEntry.findID`) and `effectiveFindResultOpenMode`, wired into `openSearchMatch(_:match:placement:)`.
- `Sources/Pre/FindInFilesView.swift`: switched empty-state hint, `FindMatchRow` quick-open buttons, and `submitFromSearchField()` modifiers to `window.effectiveFindResultOpenMode` so hover buttons and shortcuts flip live when expanding/minimizing Find.
- `Tests/EditorCoreTests/SettingsTests.swift` & `PLAN.md`: updated `findOpenResultInSetting` to test `.automatic` default and `resolved(findIsPopup:)` across all modes, and updated Step 12/16 notes.

**Verification**
- `scripts/test.sh --no-parallel`: **299 tests in 30 suites passed** (8.174 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app` (`-PreSettingsPath /tmp/pre-auto-find-test.json`):
  - From `Popup: Find`: quick-open buttons show `["Open Match as Popup", "Open Match to the Right"]`; `Return` opens the match directly in the main area (`View: splits-and-drag.md`), dismissing the Find popup.
  - Expanding `Popup: Find` via `Expand to View` → `View: Find` flips quick-open buttons live to `["Open Match in Main Area", "Open Match to the Right"]`; `Return` opens the match as a popup (`cards=["View: Find", "Popup: PopupCursorShield.swift"]`) keeping `View: Find` intact underneath.
  - Quit Pre cleanly (`pgrep -x Pre` empty).

**Needs human check** — Confirm the contextual `automatic` open behavior (popup Find → view, docked Find → popup) feels natural alongside `⌥Return` / `⌘Return`.

**Note** — Uncommitted per standing rule; prior Step 12 follow-up is committed at `084808d`.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 follow-up (4) · Modern in-page Find & Replace bar · 2026-11-24

**Request** — UI elements in Find in Page looked old (`NSTextFinder`); make it visually consistent with global Find in Files and fix the separator not covering the line-number gutter.

**Changed**
- `Sources/EditorCore/DocumentSearch.swift` (new) & `Tests/EditorCoreTests/DocumentSearchTests.swift` (new): pure UTF-16 in-document Find & Replace engine (`DocumentSearchOptions`, `findMatches` for literal/case/whole-word/regex with truncation cap, `nearestMatchIndex`/`nextMatchIndex`/`previousMatchIndex`/`exactMatchIndex` with wrap-around, and atomic `TextEdit` `replaceMatch`/`replaceAll` with regex `$1` backreferences and minimal span).
- `Sources/EditorCore/CommandRegistry.swift`: added `EditorCommand.findAndReplace` (`"Find and Replace…"`, `⌥⌘F`).
- `Sources/Pre/FindInFilesView.swift`: exposed `FindOptionButton`, `OccludableTextField`, and `FindSearchField` internally, adding optional `onShiftSubmit`, `onTab`, `onBacktab`, and `onRegisterField` hooks so in-page Find shares the exact same controls and `PopupCursorShield` behavior.
- `Sources/Pre/EditorFindBar.swift` (new): modern SwiftUI in-page Find & Replace bar (`EditorFindState` + `EditorFindBar`) matching `FindInFilesView` (`magnifyingglass`, borderless `FindSearchField`, clear button, monospaced match counter, `Aa`/`ab`/`.*` capsule, `∧`/`∨` capsule, close button, collapsible Replace row on `.background(.background.secondary)` with `Replace`/`All`, and orange regex error banner).
- `Sources/Pre/FileBuffer.swift`: disabled legacy `textView.usesFindBar`; added per-buffer `findState`, `.find` pasteboard sync, live match updates on edits (debounced above 200 KB), `showFindIndicator` stepping, undoable `Replace`/`Replace All`, Esc-dismiss in `EditorTextView.cancelOperation`, and binary-searched visible match pills in `SyntaxLayoutManager.drawBackground(forGlyphRange:at:)`.
- `Sources/Pre/MainArea.swift`: mounted `EditorFindBar` + full-width `Divider()` directly inside `FileEditor` above `TextEditorView`, so the separator covers the entire card width including `LineNumberGutter`.
- `Sources/Pre/WorkspaceWindow.swift` & `Sources/Pre/WorkspaceCommands.swift`: recognized `findState.ownsFirstResponder` in `activeEditorBuffer` and routed `Edit › Find` (`⌘F`, `⌥⌘F`, `⌘G`, `⇧⌘G`, `⌘E`) to `activeEditorBuffer` (with `NSTextFinder` fallback).
- `.agents/skills/native-editor/references/text-saving-disk.md`: documented the `EditorFindBar` architecture and why `NSTextView.usesFindBar` is avoided with a sibling `LineNumberGutter`.

**Verification**
- `scripts/test.sh --no-parallel`: **304 tests in 31 suites passed** (8.158 s), including 5 new `DocumentSearchTests`.
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly with zero new warnings.
- Verified live in signed `build/Pre.app` on `FileBuffer.swift`:
  - `⌘F` mounted `PreEditorFindBar` spanning the full card width (`x=392` toggle vs. `EditorTextView x=427.5`, covering the `47.5pt` gutter), auto-focused `PreEditorFindQueryField`, and matched `buffer` (`1 of 35`).
  - `Return` + `⌘G` stepped `1 of 35` → `3 of 35`; `Aa` toggled `3 of 35` → `2 of 25`; `⇧⌘G` stepped back to `2 of 35`; `⌥⌘F` opened the aligned Replace row (`PreEditorReplaceField`, `Replace`, `All`).
  - Cropped visual check (`build/screenshots/editor-find-bar.png`) confirmed full-width separator over the line-number gutter, matching capsule pills/spacing with `FindInFilesView`, and rounded yellow match highlight pills.
  - `Esc` dismissed the Find bar (`findBarPresent=false`) and restored focus to `AXTextArea`; quit Pre cleanly (`pgrep -x Pre` exited).

**Needs human check** — Confirm in-page Find & Replace visual polish and yellow highlight contrast in light and dark mode, Replace/Replace All undo feel, and narrow-split layout.

**Note** — Uncommitted per standing rule (alongside prior Step 12 follow-up (3)).

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 follow-up (5) · Popup open location by origin · 2026-11-24

**Request** — Popups opened by Settings, Find in Files and Find results reused the sidebar-row placement (beside the pointer at the row's height, growing out of the row). Pick a more intuitive location, with minimal travel for Find-result popups so the card doesn't fight the yellow `showFindIndicator` flash.

**Changed**
- `Sources/EditorCore/PopupPlacement.swift`: `commandFrame` (centered on the main area, upper third: ⅓ of the spare height above) and `besideFrame` (beside the source view on the roomier side so it stays visible; content centered vertically on the clicked point; centered on the main area when no side fits 420 pt or there's no view to avoid). Tests in `Tests/EditorCoreTests/PopupPlacementTests.swift` (2 new suites).
- `Sources/Pre/SwipeController.swift`: `Popup.Origin` (`.sidebar` unchanged, `.command`, `.view(source:avoiding:)`); `presentPopup(_:origin:)` → `presentPopupInPlace` opens at the resting frame with the `.paneOpen` (140 ms) spring: `.command` zooms from 97%, `.view` only fades (source frame == target). `viewOrigin(fallbackEntry:)` uses the pointer for mouse-triggered opens, else the fallback pane's center, and avoids the pane under that point (none when it's the popup being replaced). `whenPopupSettles(_:_:)` runs actions at `finishOpeningAnimation` (immediately under Reduce Motion or when not opening). Dismissal still shrinks into the sidebar row.
- `Sources/Pre/WorkspaceWindow.swift`: `presentCommandPopup` for `showSettings` / `showFindInFiles`; `presentViewPopup` for Find results, Changes "Open as Popup" and `openChanges(asPopup:)`. `openSearchMatch` in a popup scrolls the match level with the clicked result (`popupLineFraction`) and flashes `showFindIndicator` only after the popup settles.
- `Sources/Pre/FileBuffer.swift`: `goToLine(… lineFraction:)` (also carried by `PendingJump`). `Sources/Pre/FileExplorer.swift`, `Sources/Pre/GitWorkspace.swift`: "Open as Popup" uses the view origin.

**Verification**
- `scripts/test.sh`: 310 tests in 33 suites passed. (One earlier run hung idle in the ProcessRunner `toolResolverReports…` test while a second `swift test` waited on the `.build` lock; killed both and reran clean. Unrelated to this change.)
- Signed `build/Pre.app` on this repo, measured with System Events: ⇧⌘F popup 760×560 at window (285, 135), center x 665 vs main-area center 664 (the first build centered over the bounds including the sidebar icon column, 95 pt left; fixed with `centerX`). Docked Find (full main area) → clicked the line-1,014 result at window y 347 → popup 760×560 at (285, 48) already at its final frame 50 ms after the click, matched line drawn at y≈348. Quit Pre; `pgrep -x Pre` empty.
- Not exercised in the app: beside-placement with Find docked in a narrower split (unit-tested only), Settings ⌘, (same path as ⇧⌘F), explorer/Changes "Open as Popup".

**Fix after human check** — The human saw no flash and no visible animation on Find-result popups. (1) The 140 ms `.paneOpen` spring with the sidebar ramps (content fades over fraction 0.1–0.45) finished in ~30 ms, which read as a pop, and `.view` had no zoom. Both non-sidebar origins now zoom from 96% about the center using `Motion.spring` (0.42 s, critically damped), with `PopupOpenPresentation.fadesInPlace` stretching the fades to 0–0.6 for the surface and 0–0.7 for the content (`LayerState.fades`). (2) Settle actions ran inside `finishOpeningAnimation`, in the same pass that moves the shared text view from the CA host into the live card, and the move dismissed the indicator. They now run 50 ms later. Verified with `-PreSwipeDebug YES`: `settle queued` → `settle run 1` → `showFindIndicator` on the first-responder text view, and a capture just after shows the yellow indicator on the match in the settled popup. A capture at 0.6 s under `-PreAnimationScale 8` showed the card partly faded in at its final position.

**Needs human check** — Fade + 96% zoom feel for command and Find-result popups; the flash ~50 ms after settle; whether dismissing a command/view popup should fade in place instead of shrinking into its sidebar row.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Explorer views · 2026-11-24

**Request** — Make Columns the default and add Icons and other useful explorer views.

**Changed** — `Sources/Pre/FileExplorer.swift` adds the view picker, horizontally scrolling folder columns, an adaptive icon grid and a single-folder List. Outline keeps its disclosure tree. Folder navigation and file context menus reuse the existing explorer model and operations.

**Verification** — `swift build` and `scripts/build-app.sh` succeeded. In the signed bundle, opened Go › pre, read the picker through Accessibility and switched through all four values. Selecting the Sources row produced both “Files in pre” and “Files in Sources”, with EditorCore in the child list. Quit Pre and confirmed `pgrep -x Pre` returned no process.

**Needs human check** — Trackpad scrolling through deep columns and icon spacing in narrow splits.

**Note** — Mode is remembered for the lifetime of the folder explorer in its window.

**Next** — Resume PLAN.md step 13 from Current state.

Older entries are in `docs/archive/HANDOFF.md`.

## Step 12 follow-up (8) · Automatic Find in Page with live match count · 2026-11-24

**Request** — Commit the previous Find actions step (`262dfc3`), then make Find in Page in the top input bar automatic: only show the Find in Page option when there is a match, and show the number of matches while typing.

**Changed**
- `Sources/EditorCore/DocumentSearch.swift`: added `DocumentMatchCount` (with singular/plural `+` `summary`) and allocation-free `DocumentSearch.countMatches(pattern:in:options:maxMatches:)` with early exit at `maxMatches`.
- `Sources/EditorCore/CommandRegistry.swift`: added `matchCount: DocumentMatchCount?` to `UnifiedFindAction` and `inPageMatchCount` to `CommandRegistry.findActions`; when supplied, parameterized Find in Page actions are omitted whenever the active document has 0 matches (or invalid regex) and carry the live match count otherwise.
- `Sources/Pre/UnifiedMatches.swift`: passed `DocumentSearch.countMatches(pattern:in:buffer.storage.mutableString, options: buffer.findState.options, maxMatches: 1_000)` to `CommandRegistry.findActions` (zero-copy against `NSTextStorage`) and formatted the subtitle as `<fileName> · <count> match(es)`.
- `Tests/EditorCoreTests/DocumentSearchTests.swift` & `Tests/EditorCoreTests/CommandRegistryTests.swift`: added `matchCounting` and expanded `findCommandsAndUnifiedFindActions` to cover live counts, singular/plural/capped summaries, zero-match omission, invalid regex handling, and explicit vs. automatic Find in Page.

**Verification**
- `scripts/test.sh --no-parallel`: **312 tests in 33 suites passed** (8.305 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app` with `Sources/Pre/FileBuffer.swift` open:
  - `⌘K` → `presentFindBar` showed `Find “presentFindBar” in Page` (`FileBuffer.swift · 2 matches`) #1 and `Find “presentFindBar” in Files` (`pre · Find in Files`) #2.
  - Typing `X` (`presentFindBarX`, 0 matches) removed `Find “presentFindBarX” in Page` automatically, promoting `Find “presentFindBarX” in Files` to #1.
  - Pressing Backspace restored `Find “presentFindBar” in Page` (`FileBuffer.swift · 2 matches`); pressing Return opened `EditorFindBar` focused on `PreEditorFindQueryField` with `presentFindBar`.
  - Quit Pre cleanly (`pgrep -x Pre` empty).

**Needs human check** — Confirm the live match-count appearance (`<file> · N matches`) and responsiveness while typing in a large file feel right.

**Note** — Uncommitted per standing rule (`262dfc3` holds the prior Find actions commit). Archived the two oldest log entries to `docs/archive/HANDOFF.md`.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 follow-up (7) · Find in Page & Find in Files actions in unified input bar · 2026-11-24

**Request** — Add Find in Page and Find in Files actions to available commands so both are accessible through the top input bar (human confirmed: rename `Find…` to `Find in Page…` everywhere, and support both standalone commands and query-seeded `"Find ‘<query>’ in Page"` / `"Find ‘<query>’ in Files"` actions).

**Changed**
- `Sources/EditorCore/CommandRegistry.swift`: renamed `EditorCommand.find` to `"Find in Page…"` (applies to `Edit › Find`, Settings keybindings, and the top input bar), declared `["query"]` arguments for `.find` alongside `.findInFiles`, and added `UnifiedFindAction` + `CommandRegistry.findActions(for:commandsOnly:canFindInPage:canFindInFiles:)` handling explicit `find in page <term>` / `find in files <term>` prefixes (with or without `/`) and non-command fallback query actions.
- `Sources/Pre/FileBuffer.swift`: extended `presentFindBar(showReplace:query:)` to accept an optional query, sync `.find` pasteboard, immediately jump to the nearest match, and focus the Find bar query field.
- `Sources/Pre/UnifiedMatches.swift`: guaranteed deduped availability of standalone `Find in Page…` (when `activeEditorBuffer != nil`) and `Find in Files…` (when `mainFolder != nil`) with a small non-empty query boost so `/find` ranks them ahead of `Find Next`/`Find Previous`, prepended explicit prefixed Find actions, and appended fallback `Find “<query>” in Page` (`<file> · Find in Page`) and `Find “<query>” in Files` (`<workspace> · Find in Files`) before `Create <query>`.
- `Tests/EditorCoreTests/CommandRegistryTests.swift`: added `findCommandsAndUnifiedFindActions` covering command titles, arguments, fuzzy scoring, availability gating, `/` commands-only behavior, and explicit vs. fallback actions.

**Verification**
- `scripts/test.sh --no-parallel`: **311 tests in 33 suites passed** (7.913 s).
- `scripts/build-app.sh`: built and signed `build/Pre.app` cleanly.
- Verified live in signed `build/Pre.app` on this repo via System Events:
  - `Edit › Find` shows `Find in Page…` (`true`) and `Find in Files…` (`true`).
  - `⌘K` → `/find` ranks `Find in Page…` #1 and `Find in Files…` #2 above `Find Next` / `Find Previous`.
  - `⌘K` → `find in page` ranks `Find in Page…` #1.
  - `⌘K` → `presentFindBar` shows `Find “presentFindBar” in Page` (`SKILL.md · Find in Page`) #1, `Find “presentFindBar” in Files` (`pre · Find in Files`) #2, `Create presentFindBar` #3; pressing Return opened the in-page Find bar and focused `PreEditorFindQueryField` with value `presentFindBar`.
  - `⌘K` → `/find in files presentFindBar` shows `Find “presentFindBar” in Files` #1; pressing Return opened Find in Files and focused `PreFindQueryField` with value `presentFindBar`.
  - Quit Pre cleanly (`pgrep -x Pre` empty).

**Needs human check** — Confirm the top input bar ordering when typing arbitrary text (`Find “<query>” in Page` / `Find “<query>” in Files` ahead of `Create <query>`) and the `"Find in Page…"` menu title feel right.

**Note** — Uncommitted per standing rule.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 12 follow-up (6) · Find in Files opens matches in Find-in-page mode · 2026-11-24

**Request** — The yellow `showFindIndicator` flash in Find-result popups could only fire after the Core Animation opener hands the text view to the live card (moving the view dismisses the indicator). After trying to shorten that wait (synchronous settle, deferring the flash to `textViewDidMoveToWindow`, handing off at 95% spring progress: ~0.43 s from click to flash, still too long), the human chose to keep Core Animation, drop the flash, and open matches in Find-in-page mode instead.

**Changed**
- `Sources/Pre/FileBuffer.swift`: `revealSearchMatch(line:column:length:query:lineFraction:)` copies the Find in Files query and options (`Aa`, `ab`, `.*`) into the buffer's `EditorFindState`, presents the bar, selects the match (scrolling it level with the click via `lineFraction` in popups), and makes it the active match with `updateFindMatches(jumpToNearest: false)`. Focus stays in the text, not the Find field.
- `Sources/Pre/WorkspaceWindow.swift`: `openSearchMatch` calls it (now and again after 80 ms, once the bar has pushed the text down); no indicator. Removed `whenPopupSettles` from the model and `SwipeController` (it existed only for the flash). The flash-timing experiments were reverted and never committed.

**Verification**
- `swift build`; signed `build/Pre.app` on this repo. ⇧⌘F popup → "revealSearchMatch" → ↓ Return (opens in main area from a Find popup): `WorkspaceWindow.swift` showed the Find bar with the query and "1 of 1", line 1037 active-highlighted, focus `AXTextArea`. ⇧⌘F → ⌘Return to dock → clicked the `FileBuffer.swift` line-530 result at window y 179: popup 760×560 at (285, 48), Find bar with "1 of 1", line 530 drawn at y≈172 and active-highlighted. Quit Pre.
- Driving note: after launch, keystrokes can land in the unified input box or a restored editor. Open the folder with File › Open Recent through System Events and check `AXFocusedUIElement` before typing.

**Needs human check** — Whether the Find bar should take focus (so Return steps matches right away) instead of leaving it in the text; Esc in a popup now closes the Find bar before the popup.

**Next** — Begin PLAN.md step 13 (Terminal smart entries and archive); see Current state.

## Step 13 follow-up — Restore a dismissed Terminal launcher

The human reported that Go › Terminal opened a shell while leaving the default sidebar entry hidden. In `Sources/Pre/WorkspaceWindow.swift`, opening the dismissed launcher now clears its saved hidden state and returns. Opening the visible launcher starts a shell.

**Verification** — Ran `scripts/build-app.sh` and opened the signed bundle on a scratch workspace with `terminal` in its saved hidden list. Selected Go › Terminal and checked that the saved list cleared and the folder remained the active view. Selected Go › Terminal again and observed the zsh session in Go. Quit Pre and confirmed `pgrep -x Pre` found no process.

**Next** — Begin PLAN step 15 as described in Current state.

## Step 13 part 3 · Terminal archive · 2026-11-24

**Request** — Proceed to the next step, terminal archive.

**Changes** — `EditorCore/TerminalHistory.swift` stores bounded terminal output and metadata with atomic writes. The window restores history on folder open, prunes it on retention changes, and exposes it through the sidebar and unified search. The history view opens a fresh shell at the last observed directory. Settings › Environment controls the per-workspace count.

**Verification** — `scripts/build-app.sh` built and signed Pre. `scripts/test.sh --no-parallel` passed all 328 tests in 37 suites, including history round-trip, eviction, zero retention and UTF-8 truncation. An earlier parallel suite stalled and was stopped. In the bundled app, opened a temporary workspace, pressed ⌘J, ran `cd nested && echo archiveprobe`, then `exit 7`. The JSON recorded the nested cwd and exit 7. ⌘L search for archiveprobe opened history. Pressed New Terminal Here and verified `pwd > reopened-cwd.txt` wrote the nested path inside that folder. Ran `$ echo commandarchive` in unified input and quit. The archive recorded exit 0 and the command. Reopened the workspace, searched commandarchive and verified the history button through accessibility. Quit Pre and verified it exited with `pgrep -x Pre`.

**Note** — The count defaults to 20 (0–100). Zero clears history on settings resolution and disables capture. The record contains the shell path, title, optional command, last observed directory, start/close dates, known exit status and the last 64 KiB of plain text. Environment variables are excluded. Cwd sampling can miss a change immediately before process exit.

**Needs human check** — VoiceOver reading order and comfort selecting long transcripts.

**Next** — Begin PLAN step 14 using the build-tasks skill and the existing runInTerminal API. Verify a task from a folder with spaces through both the menu and unified input.

## Step 13b · Keyboard Shortcuts settings · 2026-11-24

**Request** — Proceed with implementation of 13b. Completed the existing Keyboard pane and terminal Option setting, including recorder lifecycle, scoped menu priority, structured conflict lookup, removal of conflicting keys, and global settings edit restrictions. See `KeyboardShortcutsSettings.swift`, `Keybindings.swift`, `CommandRegistry.swift` and DESIGN.md.

**Verification** — `scripts/test.sh --no-parallel` passed 327 tests in 37 suites. A parallel run also passed, although a repeat stalled in an unrelated Git test. `scripts/build-app.sh` produced the signed bundle. With `open build/Pre.app --args -PreSettingsPath <temporary directory>/settings.json`, opened Settings with ⌘,, filtered for Toggle Comment, recorded ⌘J in Text Editor, and read the scoped entry from disk. Recording the same binding for Indent showed the conflict beside both commands. Reset Indent cleared it. Open JSON opened the temporary file. Edit › Toggle Comment showed J after clicking the editor and / with the unified input focused. Quit Pre and verified exit with `pgrep -x Pre`.

**Needs human check** — Option-as-Meta with a physical keyboard and alternate input layout.

**Note** — Option-as-Meta defaults off. Scoped shortcuts take menu precedence, and additional bindings still dispatch. The recorder accepts one keystroke and Esc cancels.

**Next** — Implement the terminal archive described in Current state. Verify closing a terminal, opening its saved history and starting a shell in the saved folder.

## Persistent Terminal entry · 2026-11-24

**Request** — The human asked whether the plan has a persistent "Terminal" entry (it didn't) and to add one that, like Home, shows only while no terminal is active.

**Changes** — `SmartEntry.terminalLauncher` (id `terminal`, kind terminal, persistent). `TerminalSessions.active` (not exited) and `sidebarEntries` (the Terminal entry first while none is active, then sessions). A finished command terminal doesn't count, so the entry returns beside it. App: `terminalSidebarEntries` (only with a main folder) feeds both sidebar lists. `rawEntry` resolves it. `selectionChanged` and `open(_:splitting:)` start a terminal instead of opening it (`newTerminal(splitting:)`; a view already showing it becomes the terminal). `MainArea` shows a start view with New Terminal if it lands in a split or popup. Left swipe hides it as for Home. Show Terminal (⌘J) now considers only running terminals, starting a new one rather than bringing back a finished command. DESIGN.md (sidebar groups) and PLAN.md step 13 updated.

**Verification** — `scripts/test.sh`: 326 tests in 36 suites passed (new `TerminalLauncherTests`). In the app (`/tmp/pre term test`): the sidebar showed Terminal under Changes. Clicking it started one `zsh` with the terminal focused (Clear Screen enabled), and the row became `zsh · /tmp/pre term test`. `exit` left no shells, and the Terminal row returned. Quit Pre and verified exit.

**Needs human check** — The row in light mode. Dragging it into a split or peeking it as a popup (start view).

## Show Terminal (⌘J, ⌃`) · 2026-11-24

**Request** — The human asked what ⌘J does (nothing in Pre; Pre's Find menu has no Jump to Selection) and agreed to make it Show Terminal, since VS Code and Zed users expect ⌘J to bring up the terminal.

**Changes** — `EditorCommand.showTerminal` ("Show Terminal", File, `cmd+j`) with `additionalShortcuts` `ctrl+\`` (built-in second binding, run by `KeybindingDispatch`). `WorkspaceWindowModel.showTerminal()` (`TerminalsUI.swift`) shows and focuses the last-focused terminal (`lastTerminalID`, preferring shells over finished commands) or opens a new one. Pressed while a terminal has focus, it reopens the entry it came from and restores that responder (`showTerminalReturn`). Added to `perform(_:)` and the File menu. Test: default bindings `["cmd+j", "ctrl+\`"]`, no problems.

**Verification** — `scripts/test.sh`: 325 tests passed. In the app (`/tmp/pre term test`, `b.swift` editor focused): ⌘J opened a new terminal (one shell; Clear Screen enabled). ⌘J returned to the editor (Clear Screen disabled). ⌃` reused the same terminal, and ⌃` returned again. Typing `echo hi` after ⌘J went to the terminal; the editor text stayed `let x = 1`. Quit Pre and verified exit.

**Needs human check** — Whether ⌘J going back to the previous view (rather than hiding a panel) feels right.

## Step 13b part 1 · Scoped keybindings · 2026-11-24

**Request** — Proceed with PLAN step 13b (keyboard shortcut scopes and configuration). The human had already committed the ⌘L/typing work as `259fd84`.

**Changes** — `EditorCore/Keybindings.swift`: `KeyScope` (global; focus scopes editor, terminal, inputBox, sidebar; view scopes explorer, find, changes, settings), `KeyContext` (focus, then view kind, then global; `rank`), `KeyBinding` (key, command, scope, built-in or user), `KeyChord` (normalize, reserved keys, `display` as ⇧⌘F; no chords, because menus can't show or answer them) and `KeybindingEntry` (reads the new list form `[{key, command, when}]` with `"-command"` removal and the older `{command: key}` object; `setting(...)` writes a command's change and converts the old form). `CommandRegistry` now holds every binding, so a command can have several. Your binding beats a built-in one on the same key and scope (`shadowed`); two of yours, or two built-in ones, clash and neither applies (`problems`). `binding(forKey:in:)`, `shortcut(for:in:)`, `menuShortcut` and `with(context:)`. `EditorCommand.defaultScope` (terminal for Clear Screen/Scrollback, else global). The setting `commands.keybindings` is now "Keyboard Shortcuts" with type `.objectList` and agent policy `proposeChange`. App: `WorkspaceWindowModel.keyFocusScope` (from the first responder through `UnifiedInputField`/`CodeEditorTextView` markers, terminal, sidebar), `keyContext`, `commands` resolving for it and `commandRegistry` (published). `commandShortcut` uses `menuShortcut`. `KeybindingDispatch.swift` runs bindings no menu item answers to through `WorkspaceWindowModel.perform(_:)` (`CommandRouting.swift`). The Settings rows write the list form.

**Verification** — `scripts/test.sh`: 325 tests in 35 suites passed (new: scope resolution, list form, removal, several bindings, reserved keys, migration on write, display). In the app, with a temporary global `settings.json` of `cmd+k → home`, `cmd+j → toggleComment` (editor) and `cmd+opt+l → unifiedInput` (restored to `{}` afterwards):
- Editor focused: Clear Screen showed no shortcut and was disabled. Home showed ⇧⌘H (its first binding). ⌘K opened Home.
- Terminal focused: Clear Screen showed ⌘K and was enabled. ⌘K cleared, and Home didn't open. ⌘J did nothing. ⌥⌘L focused the input box.
- `b.swift` editor focused: ⌘J turned `let x = 1` into `// let x = 1`.

Quitting with that edit asked to save (Don't Save chosen). Quit Pre and verified exit.

**Needs human check** — Rebinding through the current plain-text Settings rows. The input box's result rows overlap when a long title wraps (seen with long `Hello/.build/...` paths; this predates the shortcuts work).

**Note** — SwiftUI menu items have no AppKit action and read as disabled, so neither `performActionForItem` nor a replayed key equivalent runs them; `perform(_:)` mirrors the menu actions (Open Folder isn't covered). Once, an edit made with ⌘/ after a ⌘Z that found nothing to undo was lost on quit with no save prompt. Two attempts to repeat it asked to save as expected; watch for it.

## Just type only, and lists no longer swallow typing · 2026-11-24

**Request** — The human prefers dropping ⌘K for the input box: the habit should be Just type, with ⌘L as the one fallback. They reported that typing in a newly opened project opened a file instead of reaching the input box, reproducible in this repo (a sidebar with many dynamic entries).

**Changes** — Removed `ShortcutAliases.swift` (the ⌘K key monitor). ⌘K is now only Edit › Clear Screen, enabled while a terminal has focus. Cause of the bug: the sidebar's SwiftUI `List` (an `NSOutlineView`) did type-to-select, so with the sidebar focused, typing "sk" selected the first `SKILL.md` row and opened it. The explorer's lists did the same. Added `NSEvent.forwardToUnifiedInput()` (`UnifiedInputBox.swift`), called first in the sidebar's existing `onKeyPress` (`SmartEntrySidebar.swift`), and `.forwardReadOnlyTyping()` on the explorer's column/list and outline lists (`FileExplorer.swift`). Updated DESIGN.md, PLAN.md (row 13b and Foundation), the native-editor skill and toolchain reference.

**Verification** — `swift build` and `scripts/build-app.sh`; no `EditorCore` changes, so tests weren't rerun (322 passed before). In the app on this repo: on the build with only the explorer fix, focusing the sidebar outline through Accessibility and typing `sk` opened `SKILL.md` (reproduced). After the sidebar fix, the same steps put `sk` in the input box (System Events focused element `AXTextField` with value `sk`). Clicking a file row in the explorer (focus `AXOutline` "Files in pre") and typing `sk` also went to the box. Opening `/tmp/pre fresh` and `/tmp/pre term test` and typing straight away went to the box. Quit Pre and verified exit (no unsaved prompt).

**Needs human check** — Opening a project from Home or Finder and typing straight away. Whether losing type-to-select in the sidebar and explorer is acceptable (arrow keys still move).

**Note** — A test click once landed in an open `SKILL.md` editor and typed `sk` into the buffer. ⌘Z restored it, nothing was saved, and `git status` is clean for that file. Confirm the focused element is a list before typing into the app.

## Shortcuts · ⌘L for the input box, ⌘K clears terminals · 2026-11-24

**Request** — The human asked whether ⌘K must stay the input-box shortcut, since it conflicts with Terminal's ⌘K, then suggested ⌘L. They approved my recommendation: ⌘L focuses the box everywhere, ⌘K stays an alias except in a terminal (Clear Screen), and Go to Line loses ⌘L, with a bare number ranking Go to Line first. They also asked whether shortcuts have scopes or priorities. They don't (one global shortcut per command in `commands.keybindings`), so PLAN gains step 13b for scoped keybindings and configuration, to come next.

**Changes** — `EditorCommand.unifiedInput` is `cmd+l`; `goToLine` has no shortcut. New `clearTerminal` (Edit › Clear Screen, `cmd+k`) and `clearTerminalScrollback` (`cmd+opt+k`), enabled while a terminal has focus (`WorkspaceWindowModel.focusedTerminalID`, set from the first responder). `TerminalController.clearScreen()` drops the scrollback and sends ⌃L to an idle shell so it redraws its prompt (a busy program gets a local clear, as in Terminal). `ShortcutAliases.swift` is a local key monitor: ⌘K outside a terminal focuses the box unless the person bound `cmd+k` elsewhere. `UnifiedMatches.matches` puts Go to Line first for `42` or `42:7` while a file is open. Updated DESIGN.md (input box), PLAN.md (new row 13b and ⌘K mentions), the native-editor skill and toolchain reference. Renamed the earlier log headings to "Step 13 part 1/2".

**Verification** — `scripts/test.sh`: 322 tests in 35 suites passed, including a new `inputBoxIsCommandLAndTerminalKeepsCommandK` and updated default-shortcut tests. In the app (`/tmp/pre term test`): with a terminal focused after `seq 1 300`, ⌘K cleared it with the prompt redrawn at the top and the box stayed unfocused (System Events `focused` false). ⌘L from the terminal focused the box. Opening `a.txt` returned focus to the editor; ⌘K focused the box, and typing `3` and Return moved the caret to line 3. Quit Pre and verified exit. Earlier, a running Pre (the human's or a leftover) was quit before launching the build.

**Needs human check** — Whether ⌘L feels right as the box shortcut. ⌘K clear while `vim` or `top` runs.

**Note** — The ⌘K test "box focused after ⌘K" was confirmed only from the editor, where the box started unfocused. Esc from the box with no earlier responder left it focused. The registry still treats `clearTerminal` as global, so a user binding on ⌘K conflicts with it until step 13b adds scopes.

## Step 13 part 2 · Command terminals and run-in-terminal API · 2026-11-24

**Request** — The human asked to commit 13a (`c063965`), described a terminal-archive idea, then said to proceed with the plan and treat that idea as reference only. So this entry does the plan's next part. The idea is carried in Next for 13c.

**Changes** — `TerminalLaunch.command` runs a command line with `<shell> -c` as a login shell. `TerminalLaunch.quote` builds a safe command line from argument arrays. `TerminalSession.command`, `.exited(code)` state with the Exited badge, `removedOnExit` (shells only), `TerminalExit.code(waitStatus:)` (signal → 128+n). App: `runInTerminal(_:workingDirectory:environmentAdditions:show:)` and `runInTerminal(executable:arguments:)` in `TerminalsUI.swift`, `rerunTerminal` (new controller in the same entry), Rerun in the pane header (`PopupLayer.swift`) and the sidebar context menu, and `$` in the unified input box (`UnifiedMatches.swift`). Fixed a vendored SwiftTerm race (`LocalProcess.processTerminated` used `WNOHANG` and could report status 0 for a failed command after Rerun). The vendored files were read-only; made them writable.

**Verification** — `scripts/test.sh`: 321 tests in 35 suites passed. In the app (`/tmp/pre term test`): `$ printf "\033[32mgreen…" $TERM; sleep 2; echo tail-line; exit 3` showed green text, `xterm-256color`, the final line, Rerun disabled while running, then a red Exited badge. Rerun restarted it (`pgrep` saw the new `-zsh -c`). `$ cd Hello && swift build` in a scratch package printed `Build complete!` and showed the success badge. After the waitpid fix, `$ sleep 0.2; exit 3` and two Reruns still showed failure. An idle left swipe on an exited terminal closed it without asking. Quit Pre and verified exit.

**Needs human check** — The block caret stays visible after a command exits. Long command titles are truncated at 40 characters.

**Note** — The first relaunch reopened a window without a folder; reopen the test folder with File › Open Recent before driving ⌘K. Once, `open build/Pre.app` brought forward a Pre the human had launched, and my ⌘K text went into its Find popup. Nothing changed; it was closed and Pre quit. Always quit Pre before `open`.

## Step 13 part 1 · Terminal smart entries · 2026-11-24

**Request** — Proceed to the next plan step (13, Terminal smart entries and archive). This entry covers the first increment: embed SwiftTerm and run terminals as sidebar entries. `$` commands, Exited/Rerun, the archive and the run-in-terminal API remain.

**Changes** — SwiftTerm doesn't build from its package with the Command Line Tools (1.19+ uses a build-tool plugin; `swift-argument-parser` ships plugins and the CLT's `PackagePlugin` module won't load; `Shaders.metal` needs `metal`). Vendored 1.18.0's `Sources/SwiftTerm` in `Vendor/SwiftTerm` (MIT, LICENSE kept, without docc, iOS and the shader) as a local package. `EditorCore/TerminalSessions.swift`: `TerminalLaunch` (login shell as `-zsh`, captured environment with `TERM`, `COLORTERM`, `TERM_PROGRAM=Pre`, `LANG` fallback, probe-only variables dropped), `TerminalSessions` (numbered titles, `terminal:N` ids, persistent entries, running badge) and busy detection from `tcgetpgrp`. `SidebarSwipeActions` gives terminals no confirmation when idle and `Terminate` when busy. App: `TerminalController.swift` (SwiftTerm view kept per session, hosted with the shared `FillView`, system colors following appearance, 0.5 s foreground poll, close by SIGHUP to the job and shell then SIGKILL after 2 s with reaping off-main) and `TerminalsUI.swift` (New Terminal, close, confirmation alerts). New `EditorCommand.newTerminal` in File (`ctrl+shift+\``). Window close and quit ask about busy terminals after unsaved files.

**Verification** — `scripts/test.sh --filter "TerminalSessionsTests|SidebarCloseTests|CommandRegistryTests"`: 31 tests passed. Full `scripts/test.sh`: 317 tests in 34 suites passed. An earlier full run stalled in `swiftpm-testing-helper` for 20 minutes while `build-app.sh` and the app were running; a rerun on its own passed. `scripts/build-app.sh`, then in `/tmp/pre term test`: File › New Terminal started `-zsh` (cwd the folder, tty, own pgid). `echo $TERM_PROGRAM $COLORTERM; pwd` printed `Pre truecolor` and the folder. `sleep 60` showed the running badge. Context menu Close Terminal showed the Terminate sheet, and Terminate killed the shell and `sleep`. ⌘K "new terminal" opened one, and `exit` removed its entry. ⌃⇧` opened one, and an idle left swipe (`scripts/swipe.swift`) closed it with no process left. A busy swipe revealed Terminate. ⇧⌘W with a busy terminal asked first (Cancel kept it). Quit asked "Quitting Pre ends them", Quit exited Pre and left no `sleep`.

**Needs human check** — Typing feel, IME and dead keys in the terminal. `vim`/`top`, resizing, selection and copy, and VoiceOver (label "Terminal zsh") are untested. Text sits flush against the card's left edge with no inset. Light-mode colors.

**Note** — Terminals are deliberately left out of restoration: `restoreArea` prunes `terminal:` IDs because no session exists. Closing a terminal can't be undone. Busy state is polled because a PTY has no event for a foreground job change.

## Pane and popup toolbar consistency · 2026-11-24

**Request and changes** — Reviewed every entry-card header branch. Unified the explorer menu, file modes, Settings scopes and standalone commands using the flat toolbar button style. Matched title and history symbols to the idle action color. Find refresh and placement actions inherit the shared style. AppKit still handles history tracking and press-and-hold menus. See `SidebarToggleButton.swift`, `PopupLayer.swift`, `HistoryButtons.swift` and `DESIGN.md`.

**Verification** — `scripts/build-app.sh` produced the signed app. Inspected a cropped explorer header and switched Columns → Icons → Columns. Used ⌘,, ⇧⌘F and Go › DESIGN.md with `swift scripts/ax-press.swift` to confirm Settings scopes/actions, disabled Refresh Search, popup placement controls, history availability and File/Unstaged segments. Quit Pre and verified exit.

**Needs human check** — Appearance in light mode and increased contrast.

**Next** — Resume PLAN.md step 13 from Current state.

## Explorer appearance and native conventions · 2026-11-24

**Request and changes** — Columns inherit the surrounding pane background in `FileExplorer.swift`. The shared header in `PopupLayer.swift` shows the current view’s symbol and opens a native menu with a checkmark. Added guidance on matching familiar macOS controls to `DESIGN.md`.

**Verification** — `scripts/build-app.sh` built and signed Pre. Opened Go › pre and switched Columns → Icons → Columns with the toolbar menu. Accessibility reported the checkmark moving to Icons. A cropped capture across the first column boundary showed matching RGB (53, 53, 53) on both sides. Quit Pre and verified exit.

**Needs human check** — Light-mode appearance.

**Next** — Resume PLAN.md step 13 from Current state.

## Explorer toolbar · 2026-11-24

Moved the explorer view selector into the shared pane and popup header in `Sources/Pre/PopupLayer.swift`, immediately before New File and New Folder. In `FileExplorer.swift` the body now shows a navigation row only for Icons and List.

**Verification** — `scripts/build-app.sh` built and signed Pre. Accessibility inspection in the docked explorer found the picker at (1010.5, 96) beside New File (1100, 92) and New Folder (1136, 92). Switched Columns → Icons → Columns. Quit Pre and verified exit.

**Needs human check** — Toolbar spacing in narrow popups.

**Next** — Resume PLAN.md step 13 from Current state.

## Step 14 follow-up bugfix · Fix crash removing task draft in TasksEditorView · 2026-11-24

**Request** — Commit the Step 14 follow-up (`4057f3e`), then fix a crash when clicking `-` on a new build config in the GUI tasks editor.

**Changes**
- `Sources/Pre/TasksEditorView.swift`: replaced array-index-based `Binding` closures and state mutators (`binding(_:_:)`, `argumentsSection`, `environmentSection`, `variablesSection`, `Run` button, and `TasksEditorState` arg/env/variable mutators) with `UUID`-keyed lookups and safe default fallbacks, and keyed the inspector `ScrollView` with `.id(draft.id)`. Previously `binding(_:_:)` did an unguarded `state.drafts[index]` read in `get`, trapping with `Index out of range` (`Pre-2026-11-24-192904.ips`) during SwiftUI's transaction flush when `deleteSelectedTask()` shrank `drafts`.

**Verification**
- `scripts/build-app.sh`: rebuilt and signed `build/Pre.app`.
- Live in signed `build/Pre.app` against a fresh workspace without `.pre/tasks.json`: opened `Configure Build`, added a target, typed in `Label`, clicked `-` (`PreTasksEditorRemoveButton`); then added two targets, added an argument and an environment variable on the second target, and clicked `-` twice back to the empty state (`ALIVE_EMPTY_STATE=true`). Quit Pre and verified exit (`pgrep -x Pre` empty).

**Next** — Continue with PLAN step 14b (Tests) from Current state.

## Step 14 follow-up · Persistent configured build targets, Configure Build GUI editor, and Step 14b (Tests) plan · 2026-11-24

**Request** — Configured build targets should by default show up as persistent entries; when there is no `tasks.json`, show a `Configure Build` entry opening a GUI `tasks.json` editor with an option to edit `tasks.json` directly; add Tests as the next step in `PLAN.md`.

**Changes**
- `Sources/EditorCore/{SmartEntry,Tasks,TaskRuns,SidebarClose,WindowFolders,CommandRegistry}.swift`: added `.tasksEditor` kind, `configureBuildID`, `task:<label>` configured build IDs/factories, `TasksLayer.fileExists`, `TaskDefinition.commandPreview`, `TasksFile.validate`/`encode`/`save` (with malformed-file overwrite protection), `TaskVariables.orderedNames`, `TaskRuns.add(id:)` for in-place reuse of `task:<label>`, `SidebarSwipeActions` (`Hide` for idle configured builds & `Configure Build`, `Stop` for running builds, immediate close for exited ad-hoc `build:N`), `WindowFolders.isTasksEditorShown`, and `EditorCommand.configureTasks` (`Configure Tasks…`).
- `Sources/Pre/TasksEditorView.swift` (new): native SwiftUI GUI `tasks.json` editor (`TasksEditorView`, `TasksEditorHeaderControls`, `TasksEditorState`) with wide two-column and compact layouts, `Workspace | Global` scope capsule, `Open JSON` and `Reveal in Finder`, malformed-file recovery banner, empty-state actions (`Add Build Target`, `Create Example tasks.json`, `Edit tasks.json Directly`), label/command/args/cwd/shell/env form with variable insertion chips, `Revert`, `Run`, and `Save`.
- `Sources/Pre/{TasksUI,TaskViews,MainArea,PopupLayer,SmartEntrySidebar,SidebarCloseUI,WorkspaceWindow,WorkspaceCommands,CommandRouting,UnifiedMatches}.swift`: emitted workspace tasks from `.pre/tasks.json` as persistent `task:<label>` sidebar entries by default (or persistent `Configure Build` when `.pre/tasks.json` is absent/empty); added `ConfiguredTaskReadyView` (command preview, cwd, execution mode, `Run`, `Edit Task…`, `Open tasks.json`), header `Run Task` / `Edit Task` controls, trailing quick Run/Stop button on configured build sidebar rows (reusing `PinButtonHitRepresentable` with hover pill & `AXButton`), in-place `task:<label>` reuse on Run/Rerun (spawning concurrent `build:N` only if already running), `Hide` vs `Close Build` handling, and `Tasks › Configure Tasks…` menu & unified input command.
- `Tests/EditorCoreTests/TasksTests.swift`: added tests for `TasksLayer.fileExists`, `TasksFile.validate`/`encode`/`save` round-trip and malformed-file protection, configured build & `Configure Build` smart entries/swipe actions, and `TaskRuns.add(id:)` reuse alongside concurrent `build:N`.
- `PLAN.md`, `DESIGN.md`: added **Step 14b. Tests** right before Step 15 (Worktrees) and documented persistent configured build targets and `Configure Build`.

**Verification**
- `scripts/test.sh --no-parallel`: **339 tests in 38 suites passed**.
- `scripts/build-app.sh`: assembled and signed `build/Pre.app`.
- Live in signed `build/Pre.app` (`-PreTasksPath "/tmp/pre build ui test/global-tasks.json"`):
  - Opened empty workspace `/tmp/pre build ui test/empty proj` (no `.pre/tasks.json`): sidebar showed persistent `Configure Build` (`Unpin Configure Build`, also listed in `Go` menu).
  - Opened `Configure Build` → verified `PreTasksEditorView`, `PreOpenTasksJSONButton`, `PreTasksScopePicker`, `PreTasksEditorOpenJSONLink`; added `Say Hi` (`echo`) via GUI and saved → `.pre/tasks.json` written, `Configure Build` disappeared, and persistent `Say Hi` appeared with trailing `Run Say Hi` button.
  - Opened `Say Hi` → verified `ConfiguredTaskReadyView` (`PreConfiguredTaskRunButton`, `PreConfiguredTaskEditButton`, `PreConfiguredTaskOpenJSONButton`, header `PreTaskRunButton` + `PreTaskEditButton`); triggered sidebar quick `Run Say Hi` → ran in place (`SAY_HI_ROWS=1`, `SUCCEEDED=true`, `PreTaskRunView`); clicked `PreTaskEditButton` → opened `TasksEditorView` popup → clicked `PreOpenTasksJSONButton` → opened `.pre/tasks.json` directly in editor.
  - Opened `/Users/ccui/Documents/pre` → verified `Build Pre` and `Test EditorCore` appear as persistent entries with trailing `Run` buttons (no `Configure Build`); inspected one window capture (`Build Pre` selected, `ConfiguredTaskReadyView` visible).
  - Quit Pre and verified exit (`pgrep -x Pre` empty); removed temp folder and capture.

**Needs human check** — Hover feel on the trailing sidebar quick Run/Stop button, trackpad left-swipe Hide/Stop on configured builds, and `TasksEditorView` + `ConfiguredTaskReadyView` polish in light and dark mode.

**Note** — Changes are uncommitted on top of `4e26095` per standing rule. Reusing `PinButtonHitRepresentable` on the trailing side of configured build rows automatically participates in `SwipeController`'s hover tracking and overflow click handling without flashing sidebar selection.

**Next** — Begin PLAN step 14b (Tests) using the `build-tasks`, `process-runner`, and `native-editor` skills: extend `.pre/tasks.json` and `TasksEditorView` for user-configured test targets (including optional single-test filter template and output parser selection: Swift Testing/XCTest, TAP, JUnit XML, or generic line-based output), build the persistent `Tests` smart entry/view (suite/case tree with pass/fail/skipped status, duration, per-test output, Run All / Rerun Failed / Run Single Test / Stop, jump to failing `file:line`), and feed failures into Problems, step 16 ranking signals, and an agent-readable snapshot. Verify with `scripts/test.sh --no-parallel` and live in `build/Pre.app` against both this repo's `scripts/test.sh --no-parallel` and a scratch project with an intentional failure.

## Build location preference · 2026-11-24

Use the signed repository bundle after building. Recorded the user’s preference in AGENTS.md. Documentation-only change. Next remains PLAN step 15.

## Problems severity segments · 2026-11-24

Requested the file-view switch appearance and one-click severity changes. TaskViews uses the shared capsule and text segments from PopupLayer. Configuration diagnostics count as errors and follow the severity and search filters.

Verified with `scripts/build-app.sh`, installed the signed bundle in ~/Applications, and opened Problems in an error-only temporary workspace. `swift scripts/ax-press.swift Warnings` produced No Matching Problems. Accessibility exposed All, Errors and Warnings as buttons and accepted a direct press on Errors. Quit Pre and verified it exited. Next remains PLAN step 15.

## Problems toolbar and installation · 2026-11-24

The user reported seeing the older view. Updated the toolbar in TaskViews.swift with a full-width filter field, compact severity menu and the shared flat toolbar button style. The earlier bundle was only in build/. Built with `scripts/build-app.sh`, copied with `ditto build/Pre.app ~/Applications/Pre.app`, and verified with `codesign --verify --strict ~/Applications/Pre.app`. Launched that installed bundle, opened a temporary malformed-task workspace and pressed ⇧⌘M. Accessibility reported Popup: Problems, Severity: All and Clear Task Problems. Quit Pre and verified it exited. Next remains PLAN step 15.

## Problems follow-up · 2026-11-24

**Request** — Surface Problems automatically and use Find-style modern rows. Updated TasksUI, TaskViews, WorkspaceWindow and the shared Find row hover state. DESIGN.md records the result-list convention.

**Verified** — `scripts/build-app.sh` signed the app. Opened a temporary workspace containing malformed `.pre/tasks.json`. Accessibility inspection showed Pin Problems and a count of one before invoking Show Problems. ⇧⌘M displayed the parsing error inside the Problems popup. Quit Pre and checked `pgrep -x Pre` returned no PID.

**Needs human check** — Hover appearance in light and dark modes. The shared sidebar accessibility description still announces a count badge as “changes.”

**Next** — Begin PLAN step 15 (Worktrees) from Current state.

## Step 14 · Tasks and running-build entries · 2026-11-24

**Request** — Proceed to the next step (PLAN step 14: Tasks and running-build entries).

**Changes**
- `Sources/EditorCore/Tasks.swift`: JSONC task file parser (`TasksFile`, stripping comments/trailing commas via existing JSONC support), schema (`{ "version": 1, "tasks": [{ "label", "command", "args", "cwd", "env", "shell" }] }`, optional `version`, direct execution by default and shell execution when `shell: true`), file locations (`<mainFolder>/.pre/tasks.json` workspace, `~/Library/Application Support/Pre/tasks.json` global), `TasksCatalog` (workspace overrides global on duplicate label; per-file fault isolation with readable `TasksLoadError`), `TaskResolver` (post-parse substitution for `${workspaceRoot}`, `${file}`, `${relativeFile}`, `${fileBasename}`, `${fileDirname}`, `${line}`, `${column}`, `${selection}`; rejects unset variables rather than substituting blanks), `TaskTrustStore` (SHA-256 fingerprint of task definition keyed by canonical workspace + label, persisted to `trusted-tasks.json`), and commented example generator.
- `Sources/EditorCore/TaskRuns.swift`: `TaskRun` (`build:N` persistent smart entries with state `.running`/`.succeeded`/`.failed(Int32)`/`.stopped`, generation counter, problem count, 64 KiB raw output cap), `OutputLinkDetector` & `IncrementalOutputScanner` (generic `path:line[:column]` detection across ANSI-stripped lines, absolute/relative/parent paths and paths with spaces, skipping URLs/timestamps), `ProblemsModel` & `TaskProblem` (window-wide deduplicated locations grouped by file/task with severity inference, `ProblemsSnapshot` for steps 17–20 agents, and `BuildErrorSignal` for step 16 curated ranking).
- `Sources/EditorCore/{SmartEntry,TerminalSessions,SidebarClose,WindowFolders,Keybindings,CommandRegistry}.swift`: added `.problems` entry kind, `.stopped` badge, `TerminalLaunch.direct(...)`, sidebar swipe `"Stop"` confirmation for running builds, `WindowFolders.isProblemsShown` / `WindowFolders.problems`, and `EditorCommand` entries `.showProblems` (`⇧⌘M`), `.editWorkspaceTasks`, `.editGlobalTasks`, `.createExampleTasks`.
- `Sources/Pre/{TasksManager,TasksUI,TaskViews}.swift`: app-wide global tasks + trust store with `-PreTasksPath` override and `FolderWatcher` live reload; workspace task loading/reloading, trust confirmation sheet showing exact resolved command/cwd/execution mode, running-build lifecycle (`runTask`, `stopTaskRun`, `rerunTaskRun`, `openProblemLocation`, `clearProblems`), `TaskRunView` (SwiftTerm + bottom problems summary bar), and `ProblemsView` (`⇧⌘M` with All/Errors/Warnings filter, search, Clear, configuration errors banner, and click-to-open).
- `Sources/Pre/{TerminalController,TerminalsUI,WorkspaceWindow,MainArea,PopupLayer,SmartEntrySidebar,SidebarCloseUI,UnsavedChangesUI,WorkspaceCommands,PreApp,CommandRouting,UnifiedMatches}.swift`: `TerminalController` PTY streaming callback, wrapped-line `path:line[:column]` link detection (single-click in build views, ⌘-click in interactive shells, hover cursor via local `.mouseMoved` monitor), hardened process-group `stop()`/`close()` (`SIGTERM`→`SIGKILL` on `-pid` and `-foreground`), `Tasks` menu, build card Stop/Rerun header buttons, sidebar context menu & busy close/quit confirmations, and unified input box task matches (`Task · Workspace` / `Task · Global`).
- `.pre/tasks.json` (git-ignored via `.pre/.gitignore`): added `Build Pre` (`scripts/build-app.sh`) and `Test EditorCore` (`scripts/test.sh --no-parallel`).
- `Tests/EditorCoreTests/TasksTests.swift`: unit tests covering JSONC parsing, fault isolation, workspace-over-global precedence, variable substitution & unset-variable rejection, direct vs shell launches, trust fingerprinting & invalidation, link detection with spaces/ANSI/wrapped lines, Problems aggregation, agent snapshot, and `BuildErrorSignal`.

**Verification**
- `scripts/test.sh --no-parallel`: **337 tests in 38 suites passed** (including all new `TasksTests`).
- `scripts/build-app.sh`: built and signed `build/Pre.app`.
- Live in signed `build/Pre.app` with `-PreTasksPath "/tmp/pre tasks step14/global-tasks.json"` and workspace `"/tmp/pre tasks step14/my project"`:
  - `Tasks` menu merged workspace + global tasks with workspace winning on `Duplicate Label`.
  - Unset `${file}` blocked launch with readable native sheet (`Couldn’t Run “Emit Problem”`).
  - With `src/Hello World.swift` open, trust sheet showed exact resolved command with spaces (`'/tmp/pre tasks step14/my project/src/Hello World.swift' '/tmp/pre tasks step14/my project'`). Running created persistent build entry, detected `src/Hello World.swift:6:5` in Problems (`⇧⌘M`) and bottom bar (inspected once in cropped capture); clicking both the Problems row and the link directly inside terminal output opened `Hello World.swift`.
  - Running a 2nd time reused cached trust (`trusted-tasks.json`, 0 sheets); editing `.pre/tasks.json` live-reloaded `Tasks` menu and re-prompted trust when `"Emit Problem"`'s definition changed.
  - `Long Job` (`trap '' TERM; sleep 47 & wait`): Stop escalated to `SIGKILL` and killed both parent shell and stubborn child (`pgrep -f "sleep 47"` empty within 2.5 s); Rerun started fresh PIDs and Stop killed them again cleanly.
  - Corrupting `.pre/tasks.json` (`{ invalid json`) surfaced the exact file/line parse error in Problems while global `Global Echo` and `Duplicate Label` remained available and ran with 0 trust sheets.
- Live on `/Users/ccui/Documents/pre` (via isolated copy + `-PreTasksPath` to avoid touching user Application Support): `Tasks` menu and unified input box listed `Build Pre` (`Task · Workspace`) and `Test EditorCore`; running `Build Pre` showed `/Users/ccui/Documents/pre/scripts/build-app.sh`, executed it to completion, and produced a freshly signed `build/Pre.app`.
- Quit Pre and verified exit (`pgrep -x Pre` empty); removed temp fixtures and capture.

**Needs human check** — Trackpad left-swipe reveal `"Stop"` on a running build, hover pointing-hand cursor over wrapped `path:line:column` links, and `TaskRunView`/`ProblemsView` spacing and contrast in light and dark mode.

**Note** — `SwiftTerm.TerminalView.mouseMoved(with:)` is `public` (not `open`), so hover link detection uses a local `.mouseMoved` monitor installed in `PreTerminalView.viewDidMoveToWindow()` and removed in `deinit`. Streaming task logs (`taskOutputLogs`) are stored off `@Published` so high-volume output does not rebuild SwiftUI per chunk. Changes are uncommitted per standing rule.

**Next** — Begin PLAN step 15 (Worktrees) using the `source-control` and `native-editor` skills: add a persistent `Worktrees` smart entry for Git repositories listing `git worktree list --porcelain`, support creating (existing or new branch, optional copy of personal `.pre/` files), opening (one window per main folder with a link back to the main checkout), and removing worktrees (confirming on uncommitted changes), plus an isolated-worktree hook for step 20 agents. Verify in a scratch repo (create on new branch, commit in new window, merge from main window, remove clean and dirty worktrees, and confirm non-repo folders show no Worktrees entry).

## Live terminal scroller · 2026-11-24

- **Request:** commit the margin change (`6c7a3c9`), then fix the right-hand bar in terminal and task views that did nothing.
- **Cause:** SwiftTerm's standalone `NSScroller` used `.overlay` style, so its knob never faded in. The track showed, but there was nothing to drag, and it stayed disabled until there was scrollback.
- **Changes:** `Vendor/SwiftTerm/.../Mac/MacTerminalView.swift` adds `hidesScrollerUntilScrollable` (alpha 0 while `!canScroll`, width still reserved). `PreTerminalView.init` (`Sources/Pre/TerminalController.swift`) sets `scrollerStyle = .legacy` and turns that option on. The quirk is now in the process-runner skill.
- **Verified:** in `build/Pre.app`: opened this repo, New Terminal. With only a prompt, there was no bar. After `seq 300`, a knob appeared at the bottom of the track. A synthetic click on the track above the knob paged up (the last visible line went from 300 to 250) and the knob moved up.
- **Follow-up (thinner bar, cursor):** `SlimTerminalScroller` (`Sources/Pre/TerminalController.swift`) is 10 pt wide, with no slot and a 5 pt tertiary-colour knob that grows to 7 pt and darkens while hovered or dragged. Vendored patches: `scrollerClass`, plus arrow cursor rects over the visible scroller. Verified with a synthetic mouse move: the arrow showed over the knob and track (hotspot 5,5) and the I-beam over the text. A synthetic drag of the knob from y 838 to 500 scrolled to around line 167.
- **Follow-up (cutoff, right edge):** AppKit's `rect(for: .knob)` is sized for the system scroller (x −3.6, width 11 in a 10 pt view), so centring on it clipped the knob. `SlimTerminalScroller` now anchors the knob 3 pt from its right edge and clears before drawing. The terminal `FillView` right inset is 0, because the reserved scroller strip already keeps text off the border. Verified: after a hover and un-hover, the knob was about 3 pt from the card border, with no clipped or leftover pixels.
- **Follow-up (Terminal.app width):** the system overlay knob measured offscreen is 6 pt wide, 3 pt from the right edge, and about 10 pt when expanded. `SlimTerminalScroller` now reserves 14 pt and draws 6 pt, or 10 pt while hovered or dragged. Built, but not visually verified: the run used a stale Pre process (`ps` start time was before the binary), and the relaunch lost focus to Terminal.
- **Note:** before scripting keystrokes, check `ps -o lstart=` against the binary's mtime and confirm Pre is frontmost.
- **Needs human check:** knob width (6 pt, 10 pt on hover) against Terminal.app, the task run view, light-mode knob contrast, and how the hover feels.


## Terminal and task output margins · 2026-11-24

- **Request:** terminal and build/task text sat against the pane border; add a reasonable margin.
- **Changes:** `FillView` (`Sources/Pre/FileBuffer.swift`) takes optional `insets` and paints the margin as a clipped layer background (`textBackgroundColor`, refreshed on appearance change); `TerminalHostView` (`Sources/Pre/TerminalController.swift`) uses top 8, left 12, bottom 8, right 8. That covers both terminal panes and task run views. The editor's `FillView` stays at zero insets.
- **Verified:** `swift build`, `scripts/build-app.sh`; opened this repo, File > New Terminal, ran `ls -la`, captured `build/screenshots/terminal-margin2.png`: there's a 12 pt left margin, and the margin color matches the terminal background in dark mode.
- **Note:** the first version used an opaque `draw(_:)` override, and the card header (back/forward, title, close) disappeared above terminals. The layer-background version shows the header; checked with fixture `minimal`, opened folder, New Terminal, `ls`.
- **Needs human check:** a task run view, and light mode.

## Configure Task rename & defer dedicated test runner · 2026-11-24

**Request** — Keep tests as ordinary configured tasks in `.pre/tasks.json`, rename `Configure Build` to `Configure Task`, defer step 14b (Tests) out of the MVP sequence, and point Next to step 15 (Worktrees).

**Changes**
- `Sources/EditorCore/SmartEntry.swift`: renamed `SmartEntry.configureBuild` display title from `"Configure Build"` to `"Configure Task"` (keeping the persisted raw ID `"configure-build"` for `.pre/main-area.json` compatibility).
- `Sources/Pre/TasksEditorView.swift`, `Sources/Pre/TaskViews.swift`: generalized build-only UI copy (`Configure Build Tasks` → `Configure Tasks`, `Add Build Target` → `Add Task`, `Remove Selected Target` → `Remove Selected Task`, default new draft label `"Build"` → `"Task"`, `Workspace build target · .pre/tasks.json` → `Workspace task · .pre/tasks.json`).
- `Tests/EditorCoreTests/TasksTests.swift`: asserted `configureEntry.title == "Configure Task"` and updated test description.
- `DESIGN.md`, `PLAN.md`: updated configured task copy, removed the separate `Tests` persistent entry proposal, moved step 14b to low-priority **Step 24 (Dedicated test runner)** after step 23, and updated step 14's Next to Worktrees.

**Verification**
- `scripts/test.sh --no-parallel`: **341 tests in 38 suites passed**.
- `scripts/build-app.sh`: assembled and signed `build/Pre.app`.
- Live in signed `build/Pre.app` against a fresh workspace without `.pre/tasks.json` (`-PreTasksPath` isolated): sidebar and `Go` menu showed `Configure Task`; clicking `Go › Configure Task` opened `View: Configure Task` (`PreTasksEditorView`); pressing `Add Task` created a draft labeled `Task` with `Add Task` and `Remove Selected Task` controls. Quit Pre and verified exit (`pgrep -x Pre` empty).

**Note** — Raw ID `SmartEntry.configureBuildID = "configure-build"` is intentionally preserved so existing `.pre/main-area.json` layouts/pins stay compatible.

**Next** — Begin PLAN step 15 (Worktrees) from Current state.

## Dynamic sidebar visibility limits · 2026-11-24

Added Recent Files and Terminal History limits to Settings › General › Sidebar using the settings schema and existing scope-aware stepper. DynamicSidebarOrder selects members by activity and preserves held rows during interaction. SidebarCloseUI applies limits to dynamic display rows, UnifiedMatches searches the full list, and WorkspaceWindow resolves a selected file even when its group is hidden.

**Verified** — `scripts/test.sh --no-parallel` passed all 341 tests. `scripts/build-app.sh` signed the repository bundle. Opened a temporary workspace with seven recent files and three archived terminals. AX showed five and one. Pinning a file brought in the sixth. At zero, only the pinned file stayed and ⌘L opened both a hidden file and an archived terminal. Unlimited showed all seven files and three terminals. Quit Pre and checked `pgrep -x Pre`.

**Final default** — The user selected eight recent files. Ran `scripts/test.sh --no-parallel` (341 passed) and `scripts/build-app.sh`. Opened a temporary workspace with ten recent files and no settings override. Accessibility reported exactly eight dynamic file rows. Quit Pre and verified exit.

**Note** — One past terminal gives quick access to the last session. Other groups have no additional display limit. Git already supplies five recent commits.

**Next** — Resume PLAN step 14b (Tests) from Current state.

## Dynamic sidebar ordering · 2026-11-24

Fast-forwarded this worktree to local main at b1e089a, then implemented the requested three modes in DynamicSidebarOrder, WorkspaceWindow, SidebarCloseUI and General settings. Activity uses window-local event order. Diagnostic ingestion records the originating run then Problems. Archived terminals start quietly and reopening one counts as activity. Hidden and persistent rows are excluded before ranking. Settings support global defaults and workspace overrides.

**Verified** — `scripts/build-app.sh` signed `build/Pre.app`. In a temporary workspace, opened Settings and ran a global task printing `example.swift:2:1: error: sample` with exit code 1. AX reported Problems above Settings. Custom group arrows wrote the revised order to the isolated settings file. Moving the pointer over the sidebar, changing the custom order on disk, and moving out held then released the sort. `scripts/test.sh --no-parallel` passed 340 tests. Quit Pre and verified exit with `pgrep -x Pre`.

**Needs human check** — Keyboard navigation feel while new diagnostics arrive.

**Next** — Resume PLAN step 14b (Tests) from Current state.

## Step 15 commit & unified pane surface design · 2026-11-25

- **Request** — Commit Step 15 first, then create a consistent, intuitive, readable visual design across `Configure Task`, `Build Pre`, `Worktrees` (preferring card-style form over full-width band), and `Settings`, including adding a hairline border to `Build Pre`'s command well.
- **Commit** — Committed Step 15 (Worktrees + focus/non-blocking deletion fixes) at `0e032a9` (`Step 15: Add Git worktrees entry, creation, window isolation, and removal`).
- **Design Pattern** (`Sources/Pre/PaneSurfaces.swift`) — Unified all four utility/form panes around three clear depth levels on `NSColor.entryCardBackground`:
  1. **Pane canvas**: `entryCardBackground` directly for scroll areas, toolbars, and footers, separated by hairline `Divider()`s (eliminating `.bar` strips in `TasksEditorView` and opaque dark `Form` / sidebar backdrops in `SettingsView`).
  2. **Contained card / read-only well** (`.paneCardSurface`): `.fill.quaternary` lift + `0.5 pt` `.separator.opacity(0.7)` hairline border — used for `Build Pre`'s `COMMAND` and `Environment` wells, `Worktrees`'s `CreateWorktreeForm` card and `linkedWorktreeBanner`, `TasksEditorView` variable chips, and matching `SettingsView`'s grouped `Form` section cards once `.scrollContentBackground(.hidden)` reveals `entryCardBackground`.
  3. **Editable text input** (`.paneInputSurface`): recessed `NSColor.textBackgroundColor` + `0.5 pt` `.separator.opacity(0.8)` hairline border (`1.5 pt` `.tint` when focused) — matching macOS `.textFieldStyle(.roundedBorder)` across `Configure Task`, `Worktrees`, and `Settings`.
- **Changes**
  - `Sources/Pre/PaneSurfaces.swift` (new): shared `paneCardSurface(cornerRadius:)` and `paneInputSurface(isFocused:cornerRadius:)` view modifiers.
  - `Sources/Pre/TaskViews.swift`: applied `.paneCardSurface` to `ConfiguredTaskReadyView`'s command (`8 pt`) and environment (`6 pt`) wells so they keep their calm contrast with crisp hairline borders.
  - `Sources/Pre/WorktreesView.swift`: restored card-style `CreateWorktreeForm` (`10 pt`) and `linkedWorktreeBanner` (`8 pt`) via `.paneCardSurface`, switched `WorktreeInputField` to `.paneInputSurface(isFocused:)` for high-contrast recessed editing, and unified `WorktreeRow` hover/pill fills to `.fill.quaternary`.
  - `Sources/Pre/TasksEditorView.swift`: removed mismatched `.background(.bar)` from top/bottom bars, aligned wide-mode selected task rows with `SettingsView`/`FindMatchRow` (`Color.accentColor.opacity(0.14)` + accent icon), and styled variable chips with `.paneCardSurface(cornerRadius: 5)`.
  - `Sources/Pre/SettingsView.swift`: added `.scrollContentBackground(.hidden)` to both grouped `Form` views, removed the darker sidebar column tint so wide and compact layouts share `entryCardBackground`, used `.paneInputSurface` on `searchField`, and replaced the blue compact `.pickerStyle(.segmented)` category bar with `CardHeaderCapsule` + `ToolbarTextSegment`.
- **Verified**
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app` on `/Users/ccui/Documents/pre`: opened all four views (`Configure Task`, `Build Pre`, `Worktrees` with `New Worktree` open, `Settings`) in a 2×2 grid, captured `build/screenshots/four-views-unified.png`, and confirmed all four panes now share the same canvas, elevated card/well border grammar, recessed editable inputs, and neutral capsule switchers; verified typing `demo` stayed focused in `PreWorktreeBranchField` (`focused=1`, `PreWorktreePathField=/Users/ccui/Documents/pre-demo`). Quit Pre and verified `pgrep -x Pre` empty.
- **Needs human check** — Visual check of all four views in **light mode**, wide-mode `Settings`/`Configure Task` splits, and dark-mode contrast/feel.
- **Note** — The unified surface changes (`PaneSurfaces.swift`, `TaskViews.swift`, `WorktreesView.swift`, `TasksEditorView.swift`, `SettingsView.swift`, `HANDOFF.md`) are uncommitted per standing rule.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) from Current state.

## Step 15 follow-up · Worktree form focus/styling & non-blocking deletion · 2026-11-24

- **Request** — Fix two issues in Worktrees: (1) the input boxes in Create Worktree had inconsistent colors and weren't treated as focused (typing triggered Just Type), and (2) deleting a worktree made the UI feel stuck briefly.
- **Causes**
  - `.forwardReadOnlyTyping()` was attached to `WorktreesView`'s parent `ScrollView`, and `forwardReadOnlyTyping()` (`UnifiedInputBox.swift`) intercepted `.onKeyPress` without checking if an editable `NSTextView` / `NSTextField` was first responder, stealing every typed character to the unified input box. `CreateWorktreeForm` also used `.textFieldStyle(.roundedBorder)` inside a custom card fill instead of matching `UnifiedInputBox` / `FindInFilesView`'s `.fill(.fill.quaternary)` + `.separator`/`.tint` border styling.
  - On worktree deletion, `removeWorktree` ran a full `git status --porcelain=v2 -z -uall` before showing any progress state; `WorkspaceWindow.onDisappear` didn't stop `FolderWatcher` (`FSEventStreamStop` also ran synchronously on `@MainActor`), so deleting a worktree's files could flood `@MainActor` with `diskChanged` events; `runGitAction` + `refreshRelatedRepoWindows` triggered back-to-back debounced `refreshGit()` passes with sequential per-worktree `git status -uall` calls; and `WorkspaceRegistry.window(for:)` / `WorktreeRow` ran `resolvingSymlinksInPath()` and `FileManager.fileExists` during SwiftUI renders.
- **Changes**
  - `Sources/Pre/UnifiedInputBox.swift`: `forwardReadOnlyTyping()` now returns `.ignored` when `window.firstResponder` is an editable `NSTextView` or `NSTextField`.
  - `Sources/Pre/FindInFilesView.swift`: added `onFocusChange` (`becomeFirstResponder` / `textDidEndEditing`) to `OccludableTextField`.
  - `Sources/Pre/WorktreesView.swift`: removed `.forwardReadOnlyTyping()` from the `ScrollView`; replaced `CreateWorktreeForm`'s fields with `WorktreeInputField` (`.fill(.fill.quaternary)` + `.separator` / `.tint` focus border matching `UnifiedInputBox` and `FindInFilesView`, auto-focus on open, Return submits, Esc cancels, Tab moves to Location); added `removingPaths` inline spinner & disabled state; avoided upfront `git status` on click (`git worktree remove` refuses dirty worktrees without touching disk, and cached change counts / open-window unsaved+busy checks still prompt immediately); stopped the closing worktree window's watcher before closing; optimistically removed the row on `git worktree remove` success with a single immediate `refreshRelatedRepoWindows`; removed `FileManager.fileExists` from `WorktreeRow.body`.
  - `Sources/EditorCore/DiskChanges.swift`: `FolderWatcher.stop()` sets a lock-protected stopped flag immediately (dropping in-flight events) and tears down `FSEventStream` asynchronously on its serial queue.
  - `Sources/Pre/WorkspaceWindow.swift`, `WorkspaceRegistry.swift`, `GitWorkspace.swift`: added `stopWatcher()` (called in `.onDisappear`), cached resolved folder paths in `WorkspaceRegistry` (`isOpenResolvedPath`), added `refreshStatus` on `runGitAction` and `immediate` on `refreshGit`, and parallelized per-worktree status probes with `withTaskGroup`.
- **Verified**
  - `scripts/test.sh --no-parallel`: **350 tests in 39 suites passed**.
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app`: `Workspace › New Worktree…` auto-focused `PreWorktreeBranchField`; real `CGEvent` typing (`demo`) stayed in `PreWorktreeBranchField` (`path=/tmp/pre-wt-debug/repo-demo`, no Just Type); Esc dismissed the form; captured `build/screenshots/worktree-form-fixed.png` confirming `.fill.quaternary` fields match `UnifiedInputBox`; deleting an open 400-file worktree returned `AXPress` in 9.2 ms and removed the row in 68.1 ms (max AX poll latency 58.6 ms); dirty worktree removal still showed the warning sheet (`AXDefaultButton=Cancel`) and deleted on `"Remove Anyway"`. Quit Pre (`pgrep -x Pre` empty).
- **Needs human check** — `CreateWorktreeForm` input box and focus-ring contrast in light and dark mode, and perceived responsiveness when deleting a large real-world worktree.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) from Current state.

## Step 15 · Worktrees · 2026-11-24

- **Request** — Proceed on the plan (PLAN step 15: Worktrees).
- **Decisions**
  - **Path convention**: New linked worktrees default to a sibling folder `<parent>/<repo>-<sanitized-branch>` (with `-2`, `-3`, … collision suffix) and remain user-editable via text field or `NSOpenPanel` (`Choose…`).
  - **What is copied into a new worktree**: Creating a worktree checks the source checkout's `.pre/` and offers opt-in checkboxes (default on when present) to copy only personal configuration files: `settings.json` and `tasks.json`. Window-specific state (`main-area.json`, `references.json`, `terminal-history.json`) is intentionally never copied, existing destination files are never overwritten, and `.pre/.gitignore` is prepared so `.pre/` stays out of Git when `git.keepDotPreOutOfGit` is enabled.
  - **How work comes back**: Worktrees commit on their own branch in their own isolated window (`Changes`, `Tasks`, `Terminal`, buffers); work returns to the main checkout through `Changes` branch tools — `Merge Branch` (`git merge --no-edit <branch>`), `Cherry-Pick Branch Tip`, and `Cherry-Pick Commit…` (`git cherry-pick <ref>`), with `CHERRY_PICK_HEAD` conflict detection/Abort/Continue — plus Unified Input (`Merge <branch> into <current>`) and the worktree row context menu.
  - **One window per main folder**: `WorkspaceRegistry.window(for:)` compares symlink-resolved canonical paths so Git's `/private/tmp/…` matches `/tmp/…`, focusing existing worktree/main windows without duplicates. Removing a worktree closes its open window first; dirty removals prompt with `NSAlert` (`Cancel` as default Return button, `"Remove Anyway"` runs `--force`).
  - **Step 20 isolated-agent hook**: `IsolatedWorktreeRequest` (deterministic branch `pre/agent/<slug>`, sibling directory `<parent>/<repo>-worktrees/<slug>`, `--lock --reason "Pre agent run <slug>"`) and `WorktreeProvisioning` protocol implemented on `WorkspaceWindowModel` (`provisionIsolatedWorktree` / `removeIsolatedWorktree`).
- **Changes**
  - `Sources/EditorCore/GitWorktree.swift`: `GitWorktree` model, `git worktree list --porcelain -z` / newline parsers, `defaultPath`, `add`/`remove`/`lock`/`unlock`/`prune` argument builders, dirty/locked error detectors, `GitWorktreeDotPreCopy`, `IsolatedWorktreeRequest`, and `WorktreeProvisioning`.
  - `Sources/EditorCore/GitBranch.swift`, `GitRemote.swift`, `GitCommit.swift`: `mergeArguments`, `cherryPickArguments`, `GitOperation.cherryPick` (`CHERRY_PICK_HEAD` 4th probe path, compatible with 3-path callers), and cherry-pick commit blocker.
  - `Sources/EditorCore/SmartEntry.swift`, `DynamicSidebarOrder.swift`, `Keybindings.swift`, `CommandRegistry.swift`: `.worktrees` persistent entry (`persistent.worktrees`, count badge when >1), `.changes` sidebar group & scope, `newWorktree` and `openMainCheckout` commands, `GitCommandContext.isLinkedWorktree`.
  - `Sources/Pre/WorktreesView.swift`: `WorktreeCreationState`, `WorkspaceWindowModel` worktree CRUD/open/refresh/Step 20 hooks, `WorktreesView` (header, linked-worktree banner, inline `CreateWorktreeForm`, `WorktreeRow` with monochrome icons/pills/context menu).
  - `Sources/Pre/GitWorkspace.swift`, `WorkspaceRegistry.swift`, `SmartEntrySidebar.swift`, `MainArea.swift`, `WorkspaceWindow.swift`, `CommandRouting.swift`, `UnifiedMatches.swift`: worktree polling & per-worktree change counts, Merge/Cherry-Pick menus and `Open Main Checkout` back-link in `Changes`, symlink-resolved window lookup, `square.stack.3d.up` icon & `"N worktrees"` badge accessibility text, `Workspace` menu items, and Unified Input matches.
  - `Tests/EditorCoreTests/GitWorktreeTests.swift`: 8 unit and live real-`git` E2E tests covering parsing, path collision numbering, selective `.pre/` copy, Step 20 requests, merge/cherry-pick/command availability, and full worktree lifecycle.
  - `.agents/skills/source-control/SKILL.md`: added durable Worktrees & `CHERRY_PICK_HEAD` notes.
- **Verified**
  - `scripts/test.sh --no-parallel`: **350 tests in 39 suites passed** (up from 342).
  - `scripts/build-app.sh`: assembled and signed `build/Pre.app` (`"Pre Local Signing"`).
  - Live in `build/Pre.app`:
    - Non-repo folder `/tmp/pre-wt-nonrepo`: `Go` menu showed `pre-wt-nonrepo`, `Terminal`, `Configure Task` — no `Worktrees` or `Changes`.
    - Scratch Git repo `/tmp/pre-wt-scratch/mainrepo` (with `.pre/settings.json` and `.pre/tasks.json` defining `Echo OK`): `Go` showed `Worktrees` (`Worktrees, 2 worktrees` in AX); `Workspace › New Worktree…` opened inline form, auto-filled `/tmp/pre-wt-scratch/mainrepo-feature-demo` for `feature/demo`, created worktree, copied `.pre/settings.json` + `.pre/tasks.json` (leaving `git status` clean via `.pre/.gitignore`), and opened `mainrepo-feature-demo` in its own window with `Echo OK` in `Go` and `Open Main Checkout` enabled.
    - Created `worktree-note.txt` in `mainrepo-feature-demo`, verified it appeared only in the worktree's `Changes`, staged and committed (`4701267 Add worktree note`) through `Changes`, clicked `Open Main Checkout` (`PreChangesOpenMainCheckoutButton`) and verified `mainrepo` came to front with no duplicate window.
    - Merged `feature/demo` into `main` from `mainrepo`'s `Changes` branch menu (`Merge “feature/demo” into “main”`), confirming `worktree-note.txt` and `4701267` appeared in `mainrepo`.
    - Removed clean `mainrepo-feature-demo` via `WorktreesView` (closed its window and removed cleanly with no prompt); created dirty `feature/dirty` (`dirty.txt`), clicked Remove, confirmed warning sheet appeared with `Cancel` as default button (`AXDefaultButton=Cancel`, kept worktree on Cancel), and `"Remove Anyway"` deleted it from disk and `git worktree list`.
    - Caught & fixed a `FlatToolbarButtonStyle()` 32pt width truncation on `+ New Worktree` / `Prune` (switched to `.bordered` `.controlSize(.small)`) and `"N changes"` accessibility text on `.worktrees` badge; re-captured `build/screenshots/worktrees-view-fixed.png` and verified clean layout (`114x20` button, `Worktrees, 2 worktrees`).
    - Quit Pre (`osascript`), verified `pgrep -x Pre` empty, removed `/tmp/pre-wt-*`.
- **Needs human check** — `WorktreesView`, inline `CreateWorktreeForm`, and `Changes` linked-worktree banner & Merge/Cherry-Pick menus in light/dark mode and narrow splits; keyboard/VoiceOver navigation during worktree creation and removal.
- **Note** — `FlatToolbarButtonStyle` enforces a 32pt width for icon-only toolbar buttons; text-labeled toolbar buttons should use `.buttonStyle(.bordered)` `.controlSize(.small)`. Older log entries (`Step 13 part 3` and earlier) archived to `docs/archive/HANDOFF.md`. Changes remain uncommitted per standing rule.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) using the `interface-intelligence` and `native-editor` skills: define the interface-intelligence protocol, deterministic curated ranking, AFM3 (`FoundationModels`) implementation, and fixture model in `EditorCore`, then wire sidebar smart boost, unified input intent preview (with mandatory confirmation), and Find in Files natural-language search proposals & result reordering. Verify with `scripts/test.sh --no-parallel` and live in `build/Pre.app` with the model on and off.

## Past terminals ordered by closing time · 2026-11-24

- **Request** — The past-terminal sidebar row didn't update to the terminal just closed; then: sort past terminals by closing time, not access.
- **Cause** — Archives were chosen by sidebar activity; a new `terminal-history:<UUID>` has none, so an older archive the user had viewed kept the one-row slot (and the held hover order sorted the new ID last).
- **Change** — `DynamicSidebarOrder.sorted` (`Sources/EditorCore/DynamicSidebarOrder.swift`) now picks and orders `.history` rows by their input order (newest closed first, as stored); activity only places the group (or rows in Entries mode), with each archive ranking at least as recent as older ones. `transfer(from:to:)` hands the closed terminal's activity and held row to its archive (`closeTerminal`, `Sources/Pre/TerminalsUI.swift`). Tests `pastTerminalsFollowClosingOrder`, updated `sidebarLimitsApplyToDynamicRows`.
- **Verified** — `scripts/test.sh --no-parallel`: 342 tests pass. In `build/Pre.app` on `/tmp/pre-scratch`: clicked the shown archive, then ⌃⇧\` + `exit` with the pointer over the sidebar; the row switched to the newly closed `zsh`.
- **Note** — `SidebarSource` must keep passing `terminalHistory` newest first; ordering relies on it.

## Consistent pane search fields · 2026-11-24

- **Request:** the Problems filter field had less contrast than the Find in Files query row. Make them consistent and check the other views.
- **Audit:** there were three header search styles. Find used a 13 pt secondary magnifier and 13 pt text with no fill. Problems used a caption-size icon, callout text and a `.fill.quaternary` box. Settings used caption and callout sizes in a bordered text-background box. The other main-area views (tasks editor, source control) have no header search field.
- **Changes:** a new `PaneSearchField` (`Sources/Pre/PopupLayer.swift`) copies the Find row's sizes and colours and has a tertiary clear button. Problems (`TaskViews.swift`) uses it with no box. Settings (`SettingsView.swift`) uses it but keeps its bordered box, because it sits at the top of the category column rather than in a header row.
- **Verified:** in `build/Pre.app` with the `minimal` fixture, I opened Problems with ⇧⌘M and captured the header. The field now has a 13 pt icon and 13 pt placeholder with no fill, the same as Find.
- **Needs human check:** whether the bordered box in Settings should also go.

## Stable text segment widths · 2026-11-24

- **Request:** the Problems view's All / Errors / Warnings segments changed width with the selection.
- **Cause:** `ToolbarTextSegment` (`Sources/Pre/PopupLayer.swift`) set the title to medium weight when selected and regular otherwise, so the selected label was wider.
- **Changes:** the segment now sizes itself to a hidden medium-weight copy of the title and overlays the visible label. This applies to every `ToolbarTextSegment`.
- **Verified:** `swift build` and `scripts/build-app.sh` succeed. Not checked visually.
- **Needs human check:** in Problems (⇧⌘M), switching between All, Errors and Warnings should leave every segment the same width.

## Step 16 polish · Unified input Tab intent trigger, configurable auto-trigger & AFM3 prewarm · 2026-11-25

- **Request** — Add a faster way to trigger unified-input intent guessing via `Tab`, keep auto-trigger on by default but make it configurable in Settings, and speed up on-device AFM3 intent inference.
- **Changes**
  - `Sources/EditorCore/SettingsSchema.swift`, `Sources/Pre/SettingsView.swift`: added global `intelligence.intentAutoTrigger` (`Bool`, default `true`, `.proposeChange`, titled `Auto-Predict Intent While Typing`) under `General › On-Device Intelligence`.
  - `Sources/EditorCore/InterfaceIntelligence.swift`, `Sources/EditorCore/AFM3Intelligence.swift`: added `prewarmIntentClassifier(for:)` on `InterfaceIntelligenceProvider` with a single-shot `IntentSessionWarmPool` (`LanguageModelSession.prewarm(promptPrefix:)` warmed on unified-input focus), compacted `classifyIntent` to a 5-field schema (`kind`, `targetID`, `payload`, `includeGlob`, `settingScope`) relying on `IntentPreviewValidator`'s deterministic reasons, and tightened `findInFiles` NL-echo/non-wildcard-glob validation.
  - `Sources/Pre/CommandResultsPopover.swift`, `Sources/Pre/UnifiedInputBox.swift`: added `Tab` (`insertTab:`) handling before `results.isShown` so `Tab` (1) skips the 180 ms debounce or attaches to an already in-flight classification for the same query without restarting, (2) displays an immediate `PreIntentLoadingRow` (`Interpreting intent…`) spinner row and auto-selects `PreIntentPreviewRow` upon arrival, (3) jumps straight to `PreIntentPreviewRow` when already visible, and (4) falls through to standard macOS focus navigation when empty/ineligible/unavailable (leaving `Shift+Tab` untouched). Added a discoverability hint when `intelligence.intentAutoTrigger == false` and no deterministic match exists.
  - `Sources/Pre/FindInFilesView.swift`: added `prewarmSearchProposal` on view appear and `focusRequest` (backing `proposeSearch` with its own one-shot warm pool and stable workspace-first prompt prefix), and gated automatic natural-language search proposals behind `intelligence.intentAutoTrigger` while keeping the manual ✨ `Propose` button always active.
  - `Tests/EditorCoreTests/InterfaceIntelligenceTests.swift`, `.agents/skills/interface-intelligence/SKILL.md`: added `intentAutoTriggerSettingSchema` test, updated live AFM3 benchmark to prewarm both `classifyIntent` and `proposeSearch`, and recorded prewarm/compact-schema measurements.
- **Verified**
  - `scripts/test.sh --no-parallel`: **361 tests in 40 suites passed**.
  - `PRE_LIVE_AFM3=1 scripts/test.sh --no-parallel --filter liveAFM3ScenarioBenchmark`: **10/10** scenarios accurate, `warm=true`, latency **`1225–1505 ms`** (down from `1640–2007 ms`).
  - `scripts/build-app.sh` + live AX in `build/Pre.app`:
    - `intelligence.intentAutoTrigger = false`: `"make font size 15"` showed `Press Tab to interpret with on-device intelligence.`, `Tab` immediately showed `AXBusyIndicator` + `Interpreting intent…`, then auto-selected `Set Font Size to 15` (`*SEL*`), and `Return` confirmed and dismissed the popover.
    - `intelligence.intentAutoTrigger = true`: `"settings"` kept deterministic row 1 selected after auto-trigger, and `Tab` jumped selection straight to row 5 (`Suggested action: Settings…`).
    - Quit Pre (`pgrep -x Pre` empty).
- **Needs human check** — Feel of `Tab` + `Interpreting intent…` spinner row in light/dark mode and the new `Auto-Predict Intent While Typing` toggle in Settings.
- **Note** — Uncommitted per standing rule.
- **Next** — Begin PLAN step 17 (Chat smart entries and AFM adapter) from Current state.

## Step 16 · Interface intelligence (AFM3) & roadmap update · 2026-11-25

- **Request** — Commit the lighter shared pane input box (`0b8291d`), proceed with PLAN step 16 (Interface intelligence / AFM3), add an on-device AFM adapter to Step 17, and add an Antigravity adapter after Codex (Step 19b).
- **Commit** — Committed lighter shared pane inputs at `0b8291d` (`Lighten shared pane input field background`).
- **Decisions**
  - **Zero-macro guided generation**: Used `DynamicGenerationSchema` + `GenerationSchema(root:dependencies:)` + `GeneratedContent` (macOS 26.0+) instead of `@Generable` macros, avoiding CLT SwiftPM macro plugin issues. Pass `dependencies: []` whenever child schemas are embedded inline (`GenerationSchema` rejects duplicating inline schemas in `dependencies:`).
  - **Prompt & validation safety**: Place `User input` at the end of `classifyIntent` prompts, cap candidate lists by `contextSize` (8192 vs 4096), map sidebar/search IDs to compact `"1"…"N"` slot enums, and validate every target against real commands, configured tasks, workspace files, and `SettingsRegistry` (`agentPolicy == .proposeChange` only; `.readOnly` settings always rejected).
  - **`find.openResultIn` revisit**: Kept result-click placement 100% deterministic (`automatic`: main area from Find popup, popup from docked Find view) per `DESIGN.md` ("Same action, same result" / "Clicks, drags and swipes never involve the model").
- **Changes**
  - `PLAN.md`: updated Step 17 to `17. Chat smart entries and AFM adapter`, added Step `19b. Antigravity adapter` after `19. Codex adapter`, and updated execution layer/order notes.
  - `Sources/EditorCore/InterfaceIntelligence.swift` (new), `AFM3Intelligence.swift` (new), `SmartEntry.swift`, `DynamicSidebarOrder.swift`: protocol `InterfaceIntelligenceProvider`, `CuratedSidebarRanker`, `CuratedInterfaceIntelligence`, `FixtureInterfaceIntelligence`, `AFM3InterfaceIntelligence` (actor-isolated greedy `IntelligenceDecisionCache`, live `SystemLanguageModel.default.availability` re-check, `#available(macOS 27, *)` variant display name), `IntentPreviewValidator`, `SearchProposalValidator`, `WorkspaceSearchEngine.looksLikeNaturalLanguageQuery`, and `DynamicSidebarOrder.sorted(..., preferredOrder:)` preserving `heldOrder` and past-terminal closing order.
  - `Sources/Pre/IntelligenceCoordinator.swift` (new), `SidebarCloseUI.swift`, `SmartEntrySidebar.swift`, `WorkspaceWindow.swift`: wired curated ranking + background AFM3 smart boost deferred while `heldSidebarOrder != nil`, non-persistent ranking reasons in tooltips/AX, and instant clearing when `intelligence.enabled` turns off.
  - `Sources/Pre/CommandResultsPopover.swift`, `UnifiedInputBox.swift`, `SettingsView.swift`: added Intent Preview section (`Suggested Action · Confirm to run`) below top deterministic matches without hijacking selection, `PreNoMatchNoteRow` when off/unavailable with 0 matches, live `PreIntelligenceStatusLabel` in Settings, and inline `PreSettingProposalBanner` (`Apply`/`Cancel`) inside Settings for `.settingChange` intents.
  - `Sources/Pre/FindInFilesView.swift`: added automatic natural-language search proposals + `PreFindProposeButton`, editable/runnable `PreFindProposalBanner` (`Edit` / `Use Search` / dismiss), bounded post-search `reorderSearchResults` with one-line reasons, `PreFindOrderToggle` (`Relevance` -> path order), and user-action guard so results never reorder after clicking a match.
  - `Tests/EditorCoreTests/InterfaceIntelligenceTests.swift` (new): 9 deterministic unit tests + opt-in `PRE_LIVE_AFM3=1` `liveAFM3ScenarioBenchmark`.
  - `.agents/skills/interface-intelligence/SKILL.md`: recorded `DynamicGenerationSchema` findings, prompt layout rules, and live AFM3 latency + scenario results.
- **Verified**
  - `scripts/test.sh --no-parallel`: **360 tests in 40 suites passed** (including all 9 deterministic `InterfaceIntelligenceTests`).
  - `PRE_LIVE_AFM3=1 scripts/test.sh --no-parallel --filter liveAFM3ScenarioBenchmark` on **AFM 3 Core Advanced (8192 tokens)**: sidebar boost `1314 ms` cold / `18 ms` cached; **10/10** Intent Preview scenarios accurate (`1640–2007 ms`, including rejecting `readOnly` `agents.claudePath` and ambiguous `"hello there"`); Find search proposals `1439–1773 ms` (`tasks\.json` in `Sources/**`, `swipeClose|SidebarHandler` in `Sources/**/*.swift`); Find result reordering `1628 ms` (promoted `Sources/EditorCore/Tasks.swift` first).
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app` (isolated `-PreSettingsPath /tmp/pre-step16-settings.json`):
    - **Model ON**: Settings `PreIntelligenceStatusLabel` reported `AFM 3 Core Advanced · Available (8192 tokens)`; unified input `"make font size 15"` showed `Suggested Action` (`Set Font Size to 15`) without hijacking deterministic row 0, and clicking it opened Settings to `Workspace › Editor › Font Size` with `PreSettingProposalBanner` (`13 → 15`, `Apply`/`Cancel`, captured `build/screenshots/step16_setting_proposal.png`); Find in Files `"where do we parse tasks.json"` auto-proposed `tasks\.json` in `Sources/**` (`PreFindProposalBanner`), `Use Search` streamed 58 matches in 13 files and reordered `Tasks.swift` to top with one-line reasons + `PreFindOrderToggle` (`Relevance`, captured `build/screenshots/step16_find_relevance.png`), and clicking `PreFindOrderToggle` restored path order; sidebar AX confirmed curated/boosted reasons on non-persistent rows.
    - **Model OFF (`intelligence.enabled = false`)**: Settings reported `Turned off in Settings`; Find in Files omitted `PreFindProposeButton`, `PreFindProposalBanner`, and `PreFindOrderToggle` while running plain search; Home window unified input with zero matches showed `No matching commands or files. On-device intelligence is off; use $ for Terminal or / for commands.`. Quit Pre (`pgrep -x Pre` empty).
  - Follow-up layout polish (2026-11-25): added Steps 25 (`Semantic & tool-assisted code search`) and 26 (`Local usage learning`) to `PLAN.md`; replaced multi-line attributed labels in `CommandResultsPopover.swift` with `TwoLinePopoverCellView` (separate single-line truncated title/detail labels + `backgroundStyle` selection tinting, `48 pt` intent row) to stop vertical clipping; restructured `FindInFilesView.proposalBanner` with a 3-row layout and `ProposalChipFlow` single-line rounded chips so narrow splits wrap cleanly instead of squeezing chips into tall ovals. Rebuilt `build/Pre.app` and verified both crops (`step16_intent_fixed_v2.png`, `step16_proposal_fixed_v2.png`).
- **Needs human check** — Light and dark mode appearance of the Intent Preview row, Settings `PreSettingProposalBanner`, Find in Files `PreFindProposalBanner`, and `Relevance` pill/reason subtitles; real-world feel of sidebar boost timing and hover deferral.
- **Next** — Begin PLAN step 17 (Chat smart entries and AFM adapter) using `agent-sessions`, `interface-intelligence`, and `native-editor` skills: add chat smart entries, main-area chat UI with streaming/context pills/copyable code blocks/cancel, and an on-device AFM3 chat adapter behind the agent adapter protocol.

## Softer shared pane input boxes · 2026-11-25

- **Request** — Commit the unified pane surface styling (`a4e218d`), then make the input box fill a bit lighter.
- **Changes**
  - `Sources/Pre/PaneSurfaces.swift`: added `NSColor.paneInputBackground` (`NSColor.underPageBackgroundColor` in Dark Mode, `RGB 53,53,53` vs `40,40,40` for raw `.textBackgroundColor`, staying recessed beneath `69,69,69` pane canvas and `76,76,76` cards; keeps `.textBackgroundColor` in Light Mode) and promoted `WorktreeInputField` into shared `PaneInputField` (backed by `OccludableTextField` + `paneInputSurface`).
  - `Sources/Pre/WorktreesView.swift` & `Sources/Pre/TasksEditorView.swift`: switched both views' single-line form fields to `PaneInputField` (keeping monospaced font and existing accessibility identifiers); `SettingsView.searchField` inherits `paneInputBackground` via `paneInputSurface`.
- **Verified**
  - `scripts/build-app.sh`: built and signed `build/Pre.app` with zero new warnings.
  - Live in `build/Pre.app` on `/Users/ccui/Documents/pre` (`build/screenshots/four-views-lighter-inputs-v3.png`): confirmed pixel-identical `(53,53,53)` input fill across `Configure Task` (`Label`), `Worktrees` (`Location`), and `Settings` (`Filter settings…`) against `(69,69,69)` canvas and `(76,76,76)` cards/wells, and verified typing `demo` stayed focused in `PreWorktreeBranchField` (`PreWorktreePathField=/Users/ccui/Documents/pre-demo`). Quit Pre (`pgrep -x Pre` empty).
- **Needs human check** — Lighter input box shade in dark mode and light mode across `Configure Task`, `Worktrees`, and `Settings`.
- **Note** — Uncommitted per standing rule.
- **Next** — Begin PLAN step 16 (Interface intelligence / AFM3) from Current state.

## Markdown user guide · 2026-11-25

- **Request** — Ship concise Markdown help for existing features, keep it current, and plan for agents to consult it.
- **Changes** — Added six topics in `docs/help/`. The build copies the Markdown to `Contents/Resources/Help` before signing. Help → Pre User Guide opens a selectable, offline reference (`UserGuide.swift`), since reworked into an in-window view. Added the documentation rule to AGENTS.md and selective CLI/AFM help context to PLAN step 17.
- **Verified** — Ran `scripts/build-app.sh`, `diff -r docs/help build/Pre.app/Contents/Resources/Help`, and `codesign --verify --strict build/Pre.app`. Opened the guide through the Help menu in the signed app, selected each of six topics via Accessibility, and read each article and the Swift task JSON from the window. Parsed the fenced JSON examples. Quit Pre and verified `pgrep -x Pre` was empty.
- **Note** — Topics use a level-one title, section headings, short paragraphs and occasional fenced examples. The source files are also readable directly by tools.
- **Next** — Begin PLAN step 17 at the chat entry and AFM adapter. Verify a task setup question receives the bundled task reference and an unrelated coding question receives no guide text.

## AFM help topic · 2026-11-25

- **Request** — Give all shipped AFM features a separate section in the manual.
- **Changes** — Added `docs/help/07-on-device-intelligence.md` covering model controls, intent previews, setting changes, search proposals, result ordering and sidebar ranking. The unified input topic points readers there.
- **Verified** — Ran `scripts/build-app.sh`, `diff -r docs/help build/Pre.app/Contents/Resources/Help`, and `codesign --verify --strict build/Pre.app`. Opened Help → Pre User Guide, selected the AFM topic, and read its four section headings through Accessibility. Quit Pre and verified `pgrep -x Pre` was empty.
- **Next** — Begin PLAN step 17 with the chat entry and AFM adapter. Extend the AFM topic once chat works in the app.

## Monochrome Help topic icons · 2026-11-25

- **Request** — Match the colors of the Help topic icons to the monochrome Settings category icons.
- **Changes** — In `Sources/Pre/UserGuide.swift`, replaced the per-topic colored filled symbols with outline symbols (`GuideTopic.symbolName`). Rows now copy `SettingsView.categoryRow`: 13 pt icon in the accent color when selected and secondary otherwise, title in primary or secondary, and 8/6 padding on a continuous rounded selection. Long titles wrap instead of truncating. Help is intentionally an in-window view, not a window with a native sidebar. Removed the superseded "Integrated Help title bar" and "Help sidebar selection" log entries and corrected the Help note in `.agents/skills/native-editor/references/toolchain-and-titlebar.md` and Current state.
- **Verified** — Ran `scripts/build-app.sh`, opened Help → Pre User Guide with the `minimal` fixture, and checked a cropped capture of the topic list. The selected row has a blue outline icon and the others are gray. "Unified input and suggestions" wraps to two lines. Quit Pre and confirmed `pgrep -x Pre` was empty.
- **Needs human check** — Light appearance.
- **Next** — Begin PLAN step 17 with the chat smart entry and AFM adapter.

## Dark Mode surface swap tried and rejected · 2026-11-25

- **Request** — Try swapping dark card and main-area colors for more contrast; then revert to the old look.
- **Changes** — None kept. The swap (cards at under-page RGB 40, main area lifted to ≈ RGB 50, inputs at text background RGB 30) was built on a throwaway branch, reviewed, and discarded.
- **Note** — The human prefers lifted cards on the darker under-page surface. Do not retry the inversion; raise contrast another way.

## Stronger dark card text (branch `dark-text-contrast`) · 2026-11-25

- **Request** — Dark Mode text on cards lacks contrast; try stronger text colors (surfaces unchanged). Keep separators at the system color. Then fix the Changes card, which didn't match other cards, and check the rest.
- **Changes** — First commit `46b78c9` set a three-level `foregroundStyle` on each card. Replaced, because SwiftUI derives `.secondary`, `Divider`, `.separator` and control bezels from it: secondary text got dimmer (181 → 165), dividers 91 → 152, and button bezels and link colors changed. Now `PaneSurfaces.swift` has `NSColor.paneLabel/paneSecondaryLabel/paneTertiaryLabel` (dark white at 92/68/40%, light = system) and `Color.paneSecondary/.paneTertiary`. Card views (Settings, Keyboard, Find, Explorer, Git, Tasks, Problems, Worktrees, Help, card header) use them in place of `.foregroundStyle(.secondary/.tertiary)`; sidebar and unified input are unchanged. AppKit: gutter numbers, history arrows, default comment color, theme `secondaryLabel`. Card consistency: Changes `List` and explorer list mode use `.scrollContentBackground(.hidden)`; commit message and Settings text fields use the new `paneTextField()` (plain field on `paneInputSurface`) instead of `.roundedBorder`.
- **Verified** — `scripts/build-app.sh`; opened `pre` and measured cropped captures (dark). Card background 68 in Changes, Worktrees, Explorer, Settings and Find. Terminal and task output keep their darker `textBackgroundColor` by design (human). Changes row bezels 86 (were 155). Settings descriptions 181 → 203, titles 230 (same as `main`). Home links blue. Quit Pre (`pgrep -x Pre` empty).
- **Needs human check** — Code editor comments and line numbers, Problems, Help, Tasks editor; Settings text fields' look; light mode.
- **Note** — Never set a multi-level `foregroundStyle` on a container to recolor text; use `.paneSecondary` / `.paneTertiary` per view. Only `46b78c9` is committed; this follow-up is uncommitted on `dark-text-contrast`.

## Step 17 part 1 · Chat entries, chat view, fixture & on-device adapters · 2026-11-25

- **Request** — "proceed" with PLAN step 17.
- **Changes**
  - EditorCore: `ChatSessions.swift` (new: `ChatProvider`, `ChatAttachment`, `ChatMessage`, `ChatDraft`, `ChatSession` with transcript reducer over `AgentEvent`, follow-up queue, active→past lifecycle; `ChatSegment` Markdown fence splitter), `ChatAdapters.swift` (new: `ChatAdapter` protocol, `FixtureChatAdapter`, `ChatPromptBuilder`, `OnDeviceChatAdapter`), `HelpContext.swift` (new: `HelpContextSelector`, `HelpPassage`), `SmartEntry.Badge` `.review`/`.failed`, `EditorCommand.newChat` (⌘K, global), `DefaultLocation` chat rule.
  - App: `ChatsUI.swift` (new: `ChatComposer`, model extension, `ChatView`, pills, code blocks with Copy, provider menu, Stop ⌘.), wiring in `WorkspaceWindow.swift`, `MainArea.swift`, `SidebarCloseUI.swift` (close = finish active / remove past), `SmartEntrySidebar.swift` (badges; Stop/Finish/Remove; New Chat with File), `FileBuffer.swift` (editor context menu), `UnifiedMatches.swift` (Ask in New Chat), `WorkspaceCommands.swift`, `CommandRouting.swift`, `IntelligenceCoordinator.swift`.
  - `docs/help/08-chats.md` (new).
- **Verified**
  - `scripts/test.sh`: 374 tests in 42 suites passed (new `ChatSessionsTests` 9, `ChatSegmentTests` 2, layout chat default 1). Help test: "How do I configure a build task for my Swift package?" → `04-terminal-and-tasks` › Define a task (with the JSON example); "Write a Swift function that reverses a linked list" → no passage.
  - Live in `build/Pre.app` on `/tmp/prechat`: File › New Chat + "How do I configure a build task?" on **On-Device Model** streamed a reply with a Guide pill (Terminal, tasks and problems › Define a task) and a copyable `json` block mirroring the bundled example; ⌘K opened a second chat; fixture chat "Fix the parser" + queued "and add tests" both ran, sidebar showed the eye review badge and Mark as Reviewed; Stop mid-reply kept partial text + "Stopped."; Finish Chat moved the row below the separator as a past chat with transcript intact; ⌘L → Math.swift then ⌘K opened the chat split beside the file with a `Math.swift` pill. Quit Pre (`pgrep -x Pre` empty).
- **Note** — The first ⌘K right after the Open panel closed didn't reach the menu (window not yet key); later ⌘K worked. Scripted editor focus via `entire contents` failed, so the selection pill is unverified live. Fixture edits are reported only (`Fixture/Example.swift`), never written. Chats aren't persisted; Undo of a chat close isn't supported.
- **Needs human check** — Chat look in light/dark, auto-scroll while streaming, selection pill from a real selection, swipe-left on chat rows.
- **Next** — See Current state.

## Step 17 · Chat launcher entry · 2026-11-25

- **Request** — Commit Step 17 part 1 (`783283f`), then add a persistent "Chat" entry like Terminal's.
- **Changes** — `SmartEntry.chatLauncher` (`id "chat"`, kind `.chat`, persistent); `ChatSessions.sidebarEntries` leads with it while no chat is active (`entries` = chats only, used when there's no main folder); `WorkspaceWindow.swift` `rawEntry`/`selectionChanged`/`open` route it to `newChat(splitting:)` and Go-menu unhide; `newChat` replaces a view showing the launcher; `MainArea.swift` placeholder with New Chat; `docs/help/08-chats.md`; test `chatLauncherShowsWhileNoChatIsActive`.
- **Verified** — `scripts/test.sh --filter "ChatSessionsTests|TerminalSessionsTests|SidebarListTests"`: 28 passed. Live on `/tmp/prechat` with a fresh build: sidebar `prechat, Chat, Terminal, Configure Task`; clicking Chat opened "New Chat" split beside `Math.swift` in the same row position with the composer focused (typing enabled Send); Finish Chat brought the Chat row back. Quit Pre.
- **Note** — An older Pre was still running from 09:13 and `open` reused it; check `ps -o lstart=` against the binary before driving.
- **Next** — See Current state.

## Step 17 · Left swipe on chat and terminal entries · 2026-11-25

- **Request** — Commit the Chat launcher (`3048b86`), then make left swipe on chats work like terminals (confirm only while running), and show Hide when swiping the Terminal and Chat entries that have no session.
- **Changes** — `SidebarSwipeActions.for` (`SidebarClose.swift`): Terminal/Chat launchers → `.confirm("Hide")`; chats → `.confirm("Stop")` while running, else close immediately (active → finish to past chat, past → remove). `swipeActions` counts a running chat as busy (`SidebarCloseUI.swift`). Help: `01-workspaces.md`, `08-chats.md`. Test `leftSwipeOnTerminalsAndChatsAsksOnlyWhileRunningAndLaunchersAskHide`.
- **Verified** — `scripts/test.sh`: 376 tests passed. Live (`swift scripts/swipe.swift 100 <row y> -120 0 12` on `/tmp/prechat`): Chat and Terminal launchers revealed **Hide** (Esc kept them); a running fixture chat revealed **Stop**; pressing it (title-only AX match) finished the chat; an idle active chat swiped straight to past chats ("hi" below the separator, Chat launcher back); swiping a past chat removed it. Quit Pre.
- **Note** — `scripts/ax-press.swift` matches title or label, so the chat view's Stop (label) wins over the sidebar's Stop (title); match the title only to press the swipe button. A finished chat's row slides out and reappears below the separator (`beginClosingRow` clears after the layout duration).
- **Needs human check** — Feel of a chat row sliding out and reappearing as a past chat; Hide on the Terminal/Chat entries.
- **Next** — See Current state.

## Step 17 · Closing chat and terminal views ends them · 2026-11-25

- **Request** — Commit the swipe change (`f1f325a`). Then, since × and − did the same thing and an unsaved file's close really closes it, make × / ⌘W on a chat or terminal view end it.
- **Changes** — `requestCloseView` (`UnsavedChangesUI.swift`): a live terminal → `confirmTerminate` then `closeTerminal` (becomes a past terminal); an active chat → new `confirmStopChat` (`ChatsUI.swift`, asks only while a reply runs) then `finishChat` + `closeView`. Past chats, past terminals and the launchers just close the view. The context-menu close on a running chat now asks too (`closeFromSidebar`). − (Minimize to Sidebar) is unchanged. Help: `01-workspaces.md`, `04-terminal-and-tasks.md`, `08-chats.md`.
- **Verified** — `swift build`; live in a fresh `build/Pre.app` on `/tmp/pre-scratch`: idle terminal ⌘W → ended, Terminal entry back, past `zsh` row; `sleep 60` then ⌘W → "Terminate the running process in “zsh”?" sheet, Cancel kept it, Terminate ended it; idle on-device chat ⌘W → past chat, Chat entry back; running chat ⌘W → "Stop the reply in …?" sheet, Cancel kept it, Stop finished it and closed the view. Quit Pre.
- **Note** — Return from `osascript keystroke` didn't press the Terminate sheet's default button; pressing it through AX worked. Not investigated (the alert itself is unchanged).
- **Needs human check** — Return/Esc on the Terminate and Stop sheets with a real keyboard.
- **Next** — See Current state.

## Step 17 · Closing any view ends or resets its entry · 2026-11-25

- **Request** — Commit `34a2323`, then make × / ⌘W consistent for every sidebar item: persistent views reset to their initial state, tasks terminate.
- **Changes** — `ViewCloseAction` (`Sources/EditorCore/ViewClose.swift`, tests `ViewCloseTests`): unsaved → Save/Discard; terminal → end; chat → finish; configured task → stop + clear (`resetConfiguredTask`, entry stays); ad-hoc run → end; home/folders/Changes/Worktrees/Find/Problems/Settings/Help/task editor → reset; files, past chats/terminals, launchers → close view. `requestCloseView` dispatches on it (`UnsavedChangesUI.swift`) with `resetViewState`: new explorer (`resetExplorer`), commit message/options cleared, `WorkspaceFindState.reset()`, `SettingsViewState.reset()`, Guide filter/selection, `TasksEditorState.reset()` (drafts ask Save/Discard/Cancel first), worktree sheet closed unless creating. Problems' filter is view-owned and already resets. Popups still only dismiss (× is their Esc). Help: `01-workspaces.md`, `04-terminal-and-tasks.md`.
- **Verified** — `scripts/test.sh`: 378 passed. Live on `/tmp/pre-scratch` (task `Wait` = `sleep 60`): running task ⌘W → Terminate sheet → process gone, row back to **Run Wait**; explorer with `sub` selected (b.txt column) ⌘W → reopened collapsed; Find expanded to a view with results ⌘W → reopened empty. Quit Pre.
- **Note** — Swipe-left/context-menu Hide still only hides (⌘Z restores exactly), it doesn't reset. Find and other ⇧⌘ entries open as popups first; ⌘W there dismisses.
- **Needs human check** — Settings, Changes (commit message cleared), User Guide and task-editor Save/Discard prompt on close; whether popups' × should also reset.
- **Next** — See Current state.

## Sidebar limits for commits and past chats · 2026-11-25

- **Request** — Asked why only recent files and past terminals had sidebar limits (commits were a hardcoded `git log -5` from step 6, and past chats were unlimited). Then: make commits and past chats configurable, both defaulting to 3.
- **Changes** — New settings `sidebar.visibleRecentCommits` (0–20, default 3) and `sidebar.visiblePastChats` (0–100 or Unlimited, default 3) in `SettingsSchema.swift`, with steppers in Settings › General › Sidebar (`SettingsView.swift`). Git now loads `SettingKey.loadedCommitCount` (20) commits (`GitWorkspace.swift`) so ⌘L can find older ones. `DynamicSidebarOrder.sorted` keeps the first N rows of `.history`, `.commits` and `.chats` in input order (newest first), not by activity. `ChatSessions.sidebarEntries` lists past chats newest finished first. Active chats are persistent, so the limit never hides them. Limits passed from `SidebarCloseUI.swift`. Help: `06-settings.md` (new Sidebar section).
- **Verified** — `scripts/test.sh --filter "DynamicSidebarOrder|commitAndPastChat|pastChatsList|ChatSessions|Settings|Sidebar"`: 69 passed, including new `commitAndPastChatLimitsKeepTheNewest` and `pastChatsListNewestFinishedFirst`. `scripts/build-app.sh`, opened `/tmp/precommits` (6 commits): AX sidebar showed Commit 6, 5, 4 only; ⌘L "Commit 1" listed the commit. Quit Pre (`pgrep -x Pre` empty).
- **Untested in app** — The past-chat limit with real finished chats (unit tests only).
- **Note** — Commits have no Unlimited option, because the sidebar can only show what Git loads (20).

## Chat composer text centered · 2026-11-25

- **Request** — Commit (done: `8335bee` Step 17: Chat profiles, `536cf81` Temporary items list), then fix text no longer vertically centered in the chat input box.
- **Changes** — `Sources/Pre/ChatsUI.swift`: the composer row stays bottom-aligned, but the field gets `minHeight` and the profile menu, Stop and Send get `height` of `ChatView.rowHeight` (28 pt). Before, a ~17 pt text line bottom-aligned beside the ~24 pt Send icon put the text and menu label about 3 pt below the bar's middle.
- **Verified** — In `build/Pre.app`, File › New Chat, cropped capture of the composer: placeholder and Send icon centers now within ~1 pt of the bar's middle (were ~3–4 pt low). Typing three lines (⌥Return) grows the field upward with the menu and Send at the bottom.
- **Needs human check** — With several lines, Send sits ~5 pt above the last line's middle; say if it should line up with the last line instead.

## Temporary items list · 2026-11-25

- **Request** — Asked whether a document tracks temporary items such as the Prototype menu; then: keep the Fixture chat profile for now and document it with every other temporary item.
- **Changes** — New `docs/TEMPORARY.md`: visible items (Prototype › Sidebar Contents and Group Separator, Fixture chat profile), launch arguments/defaults (`PreSidebarFixture`, `PreIntelligenceFixture`, `PreSwipeDebug`, `PreSwipeDisabled`, `PreAnimationScale`, `PreFindDebug`, `PreSettingsDebug`, `PreIntelligenceDebug`), the legacy UserDefaults migration in `SettingsManager.swift`, and `PRE_LIVE_AFM3`. Each has a Keep / Hide / Remove plan. AGENTS.md (CLAUDE.md links to it): new rule to list temporary additions there in the same step.
- **Verified** — Found by grepping `Sources`, `Tests` and `scripts` for `UserDefaults` keys, environment variables, `NSLog`, TODO/temporary comments and `Prototype`. A `PreChatClose` stack-trace log seen in `/tmp/pre.log` came from an older build and is not in the current source.
- **Needs human check** — Confirm Gap with Line as the sidebar separator so the other styles and that Prototype item can go.

## Step 17 part 2a · Chat profiles · 2026-11-25

- **Request** — Proceed on step 17 (first remaining item: profiles in settings).
- **Changes** — `Sources/EditorCore/ChatProfiles.swift` (`ChatProfile`, built-in Ask / Plan / Fixture, `ChatProfiles` parsing `agent.chatProfiles` with problems, `defaultProfile`, `choices(for:)`, `settingValue`). `ChatSession.profile` + `select(_:)` (provider locked after the first message), `ChatMessage.profile`, row detail shows the profile unless Ask/Fixture. `ChatTurnRequest.profile`; `ChatPromptBuilder.instructions(for:)` appends profile instructions (also counted in the budget). Settings: `agent.chatProfile` (string) and `agent.chatProfiles` (objectList), both workspace scope; `ChatProfilesSection` in Settings › Agents (Customize built-ins, Add Profile, inline name/provider/summary/instructions editor with 500 ms debounced writes, remove). `WorkspaceWindowModel.chatProfiles` reloads with settings; profile problems join `settingsProblems`. Composer menu lists profiles with summaries plus Edit Profiles… (`showSettings(focusKey:)`). Empty chat state shows profile · provider and summary. Help: `08-chats.md` Providers → Profiles.
- **Verified** — `scripts/test.sh --filter "ChatProfiles|ChatSessions|Settings"`: 30 passed (new `ChatProfilesTests`: built-ins, custom append/replace/problems, round-trip, default by setting and availability, switch locked after first message, instructions join). In `build/Pre.app`: File › New Chat showed "Ask · On-Device Model" with an Ask menu; the menu listed Ask, Plan, Fixture with summaries and Edit Profiles…; picking Fixture switched the empty state; Edit Profiles… opened Settings › Agents with Chat Profiles at the top. Did not click Add Profile (would write the human's global settings).
- **Note** — Plan profile output shape is the contract for plan saving (next sub-steps). CLI providers (steps 18–19b) add `ChatProvider` cases; profiles with unknown providers are reported, not dropped silently.

## Step 17: Project plan · 2026-11-25

- **Request** — Commit (done: `0743878`, `4186a37`) and proceed with step 17: draft and save a project plan, see the next step after reopening, start a step in a chat.
- **Changes** — New `Sources/EditorCore/ProjectPlan.swift` (parse a Plan reply or `.pre/plan.md`, `markdown`, `load`/`save`, `nextStepIndex`, `delegationPrompt(for:)`); `SmartEntry.Kind.plan`, `SmartEntry.plan(nextStep:)` (persistent, detail "Next: …", grouped with chats). New `Sources/Pre/PlanUI.swift` (`reloadPlan` on open/watcher/disk change, `savePlanFromChat` asks before replacing and keeps status by title, `setPlanStep`, `startPlanStep`, `revisePlanInChat`, `PlanView`). `ChatsUI.swift`: **Save as Project Plan** bar under a finished plan-shaped reply ("Saved as the project plan · Show Plan" once saved); Plan entry leads the chat rows. `MainArea.swift` routes `.plan`. Tests `ProjectPlanTests` (6). Help `08-chats.md` › Plan your project; agent-sessions skill.
- **Verified** — `scripts/test.sh --filter "ProjectPlan|ChatSessions|ChatProfiles|ViewClose|DynamicSidebarOrder|Keybindings"`: 33 passed (one test is the live AFM3 reply: fenced, bold labels, per-step blockers). In `build/Pre.app` on scratch folder `/tmp/plan-scratch` with AFM3: Plan profile, "Plan a small notes app…" → bar "Save as Project Plan · 3 steps · no blockers" → `.pre/plan.md` written, sidebar `Plan, Next: Set up file structure`; Plan view shows goal/steps/blockers; Start in Chat on step 1 → composer has step + "done when" + goal, file shows `[~]`; quit and reopen the folder → Plan entry still shows the next step; clicking step 1's circle → `[x]`, Next moves to step 2; Revise in Chat → Plan chat with `plan.md` pill.
- **Outstanding** — On the first try the Save bar didn't appear under an identical-looking reply; a rebuild and retry showed it, and I couldn't reproduce the miss. The Help selector attached "Editing files › Find and replace" to the notes-app planning question, and the model then wrote Pre shortcuts into the plan's "done when" lines (HelpContextSelector false positive, pre-existing). Relaunched windows came back without their folder this session (check whether this is restoration without `-NSQuitAlwaysKeepsWindows`). No way to delete a plan in the UI (delete `.pre/plan.md`).
- **Needs human check** — Plan view light/dark look and spacing; whether Start in Chat should send immediately instead of filling the composer.

## Step 17: Chat messages as an intent preview target · 2026-11-25

- **Request** — Continue step 17 (part 2: intent preview `chatMessage` target).
- **Changes** — `Sources/EditorCore/InterfaceIntelligence.swift`: `IntentCandidateChat`, `IntentPreviewRequest.availableChats` (in the cache key), `IntentAction.chatMessage(message:chatID:)`, `RawIntentProposal.Kind.chatMessage`; the validator sends the typed text unchanged, matches `targetID` to an active chat by id or title, else proposes a new chat ("Ask in Chat" / "Send"). `AFM3Intelligence.swift`: rule 7 and a `Chats:` list in the prompt. App: `makeIntentPreviewRequest` passes active chats; `confirmIntentPreview` opens and sends to the chat (restoring that composer's draft) or calls `newChat(prompt:send:)`; popover symbol. Help: `07-on-device-intelligence.md`, `08-chats.md`. Skill: interface-intelligence.
- **Verified** — `scripts/test.sh --filter "InterfaceIntelligence"`: 12 passed, including new `chatMessageIntent`. In `build/Pre.app` on this repo with AFM3, reading the suggestion through AX: the 10 earlier scenarios keep their kinds; "explain how chat profiles are stored" → Ask in New Chat, Return → chat created, on-device reply streamed; "in the explain how chat profiles are stored chat, ask which scope wins" → Send to that chat, Return → second message and reply in the same chat, no new entry.
- **Note** — "run the test suite" proposes Build Pre here (task is "Test EditorCore"); pre-existing, not addressed.
- **Needs human check** — whether chat suggestions now win too often over Find for code questions in daily use.

## Step 17: Find results and Problems as chat context · 2026-11-25

- **Request** — Proceed on step 17 (part 2, first item: Find results and Problems as attachments).
- **Changes** — `Sources/EditorCore/ChatSessions.swift`: `ChatAttachment.findResults(_:results:wasTruncated:limit:)` (search line with options, then each file's matched lines; stops at `textLimit` and says how many files it left out) and `.problems(_:configurationErrors:limit:)` (`path:line:col: severity: message [task]`, tasks.json errors then errors before warnings). `Sources/Pre/ChatsUI.swift`: `activeChatContext()` (⌘K attaches Find results or Problems when that view is focused, else the editor context), `findChatContext()`, `problemsChatContext()`. **Ask in Chat** buttons in `FindHeaderControls` (`FindInFilesView.swift`) and the Problems header (`TaskViews.swift`). Help: `docs/help/08-chats.md`.
- **Verified** — `scripts/test.sh --filter "ChatSessions|ChatProfiles"`: 20 passed, including new `findResultsAttachmentListsMatchedLinesAndBoundsFiles` and `problemsAttachmentPutsErrorsFirst`. In `build/Pre.app` on this repo: Find popup, query `ChatAttachment.problems`, click Ask in Chat → popup closes, New Chat opens right of the file with the pill `Find “ChatAttachment.problems”`.
- **Untested** — Problems › Ask in Chat and ⌘K from a focused Find/Problems view in the app (no problems present; scripted keystrokes land in the unified input box rather than the Find field — click the field first). Note: a full `scripts/test.sh` ran >10 min this session and was stopped; run it once unattended to see whether it is just slow or hangs.

## Step 17: Plan follow-ups (Guide passages, Delete Plan, restoration check) · 2026-11-25

- **Request** — Commit (done: `c828128` Step 17: Project plan), then fix the reproducible open issues.
- **Changes** — `HelpContext.swift`: `asksAboutPre` gate, so only a question (question word or `?`) or a message naming Pre gets a Guide passage. `PlanUI.swift`: **Delete Plan…** in the Plan view (asks first, removes `.pre/plan.md`); `reloadPlan` removes the Plan entry and views when the file disappears (here or on disk). Help `08-chats.md`; native-editor skill (restoration timing).
- **Verified** — `scripts/test.sh --filter "ChatSessionsTests"`: 15 passed, including new `instructionThatSharesWordsWithTheGuideGetsNoPassage` (the recorded "Plan a small notes app: … editing a note, and search." now gets nil; "explain how chat profiles are stored" still gets 08-chats). In `build/Pre.app` on `/tmp/plan-scratch`: Delete Plan… → Delete → `plan.md` gone, Plan entry and view gone; writing `plan.md` from the shell → `Plan, Next: First` appears; `rm` → entry gone. Restoration with `-NSQuitAlwaysKeepsWindows YES`: open folder, wait 6 s, quit, relaunch → `plan-scratch` restored.
- **Not fixed** — Restoration losing the folder: not a bug (no flag = macOS closes windows on quit; with the flag it failed only when quitting seconds after opening). The once-missing Save as Project Plan bar: not reproduced.

## Step 17: Chat persistence · 2026-11-25

- **Request** — Proceed with step 17 (remaining: persist chats per workspace).
- **Changes** — New `Sources/EditorCore/ChatArchive.swift` (`.pre/chats/<n>.json` per chat: title, provider, profile, messages + attachments, finished, `interrupted`; `load`/`save`/`delete`/`sync`); `ChatMessage` is `Codable`; `ChatSessions.restore` (numbers new chats after restored ones). App: `ChatsUI.swift` `restoreChats(main:)` (called from `open(main:)` before the area restores) and `saveChats()`; `WorkspaceWindow.swift` saves on a 1 s debounce of `$chats` and on window close; `applicationWillTerminate` saves every window. Empty never-sent chats aren't written. Tests `ChatArchiveTests` (3). Help `08-chats.md` › Saved chats; agent-sessions skill.
- **Verified** — `scripts/test.sh --filter "ChatArchive|ChatSessions"`: 18 passed. In `build/Pre.app` with `-NSQuitAlwaysKeepsWindows YES` on `/tmp/chat-scratch`: ⌘K, "What is a closure in Swift? One sentence." → AFM3 reply; `.pre/chats/1.json` written with both messages; ⌘W → file gains `finished`; quit, relaunch → window restored, sidebar shows the past chat below the separator with the Chat launcher, clicking it shows the full transcript (capture `build/screenshots/chat-restore.png`).
- **Untested in app** — Quitting mid-reply (the "Stopped when Pre quit." notice is unit-tested only); removing a past chat deleting its file (unit-tested).
- **Note** — Composer drafts, queued follow-ups and unreviewed-edit state aren't saved. Every save touches `.pre/` under the main folder, which triggers `refreshGit` via the watcher (as plan saves do); the 1 s debounce keeps that rare.

## Step 17 follow-up · Group saved terminals in Add Context

- **Request** — Repeated shell names crowded out the other attachment choices.
- **Changes** — ChatContextPicker groups archived terminals behind a collapsed disclosure. Rows and new attachment pills identify the working folder, close timestamp and recorded command when available. Updated chat help.
- **Verification** — `scripts/build-app.sh` built and signed the bundle. Opened a scratch workspace with 20 saved terminals and a new chat. The scripted accessibility check could not confirm the disclosure interaction.
- **Needs human check** — Open chat +, expand Terminal History, and select a session by its folder and closing time.
- **Next** — Continue PLAN step 18 as described in Current state.

## Step 17 follow-up · Terminal and build context

- **Request and changes** — Attach terminal and build output through the composer picker or sidebar Add to Chat. ChatContextPicker snapshots the newest 12,000 characters and supports archived terminal output. Added attachment kinds, pill icons and chat help.
- **Verification** — `scripts/test.sh --filter '[Cc]hat'` passed 29 tests. `scripts/build-app.sh` built the signed bundle. The new menu interactions were not exercised.
- **Next** — Continue PLAN step 18 as described in Current state.

## Step 17 follow-up · Chat composer alignment · 2026-11-25

- **Request and changes** — Prevent recurring composer alignment drift and lighten the context search field. In `ChatsUI.swift`, `composerActions` centers all controls in one row beside the growing message. In `ChatContextPicker.swift`, the search uses the shared pane text field style.
- **Verification** — Ran `scripts/build-app.sh`, opened the bundle and pressed ⌘K. Accessibility frames for the single-line field, +, Profile and Send all centered at y=888 pt. After two ⌥Returns the field grew from 16 to 48 pt and the controls stayed centered at y=888. Opened + and inspected the dark search field and focus border in a cropped capture. Quit Pre and verified exit.
- **Note** — Put future composer actions in the shared actions group. Stop uses the group too; its running state was not separately exercised.
- **Next** — Continue PLAN step 18 from Current state and verify the fixture stream and signed-out UI.

## Step 17 follow-up · Manual chat context · 2026-11-25

- **Request and changes** — Add source-side Add to Chat and a composer context picker. Routing in `ChatsUI.swift` preserves draft text, opens a draft if no chat is active, and offers active chat titles when several are available. `ChatContextPicker.swift` uses the quick-open file scan, editor selection snapshots, Find, Problems and earlier attachments. Source actions live in FileBuffer, SmartEntrySidebar, FindInFilesView and TaskViews. Usage is in `docs/help/08-chats.md`.
- **Verified** — `scripts/test.sh --filter '[Cc]hat'` passed 29 tests. `scripts/build-app.sh` signed the bundle. Opened a scratch folder in `build/Pre.app`, used the Fixture profile, attached Example.txt from + and sent it. Changed the disk file, chose Use Again and sent a follow-up. Both archived messages contained the original text. Searched for the changed text in Find, used the match’s Add to Chat, and observed a removable Example.txt:1 in the current empty draft. Quit Pre and verified exit with `pgrep -x Pre`.
- **Coverage** — Editor, sidebar file, Problems and multiple-target menu paths compiled but were not individually exercised.
- **Note** — AFM context suggestions belong to step 25 and require explicit selection. Main-file picks take current buffer contents when available. Reuse takes the stored snapshot.
- **Next** — Start PLAN step 18 with the Claude adapter and session archive changes specified in Current state. Verify a recorded stream and the bundled app’s signed-out UI.

## Step 17 follow-up · Click context pills to pin · 2026-11-25

- **Request** — Commit the previous context changes, then replace the pin button with pill clicks and style unpinned context with a lighter fill and dashed border.
- **Changes** — Committed open-view context and default manual pins as `199da4d`. In `ChatsUI.swift`, the pill label toggles pinning through a plain SwiftUI button with an accessible action label. The × has its own hit area. Unpinned composer pills use a 5% fill and dashed stroke. Updated `docs/help/08-chats.md`.
- **Verified** — `scripts/build-app.sh` built the bundle with ad-hoc signing. Clicked the Beta.txt pill label in the bundle to pin it, clicked again to unpin it, then clicked × and confirmed the suggestion disappeared from that chat. A cropped dark-mode capture showed the solid pinned pills and the lighter dashed unpinned pill. Pre exited after verification.
- **Next** — Resume PLAN step 18 as described in Current state.

## Step 17 follow-up · Pin manual chat context by default · 2026-11-25

- **Request** — Start manually added chat context pinned.
- **Changes** — `ChatsUI.swift` shares pinning across explicit new-chat attachments, Add to Chat, the picker and Use Again. Repeated additions of the same snapshot reuse its pin. `FileBuffer.swift` passes the editor's selection or file explicitly from its New Chat context menu. Updated the Chats guide and agent-sessions skill.
- **Verified** — `scripts/test.sh --filter 'ChatArchiveTests|ChatSessionsTests|ChatProfilesTests'` passed 26 tests. `scripts/build-app.sh` built the bundle with ad-hoc signing. In `build/Pre.app`, picked Alpha.txt through **+**, saw its filled pin, sent a Fixture message and verified the pin remained in the archive. Used the editor's New Chat with Selection and Add to Chat menu actions to pin two distinct selections, then verified both snapshots were saved before the first message. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 as described in Current state.

## Step 17 follow-up · Open-view chat context · 2026-11-25

- **Request** — Automatically include selected text and other open views in chat. Add pin and dismiss controls.
- **Changes** — `ChatSuggestions.swift` derives sources from open panes and the popup, with editor selections first among suggestions. `ChatsUI.swift` captures snapshots when pinned or sent. Dismissals are per chat and clear when their source closes. Pins survive source closure and relaunch via `ChatSession.pinnedContext` and `ChatArchive` v2. Updated the Chats guide and agent-sessions skill.
- **Verified** — `swift build` passed. `scripts/test.sh --filter 'ChatArchiveTests|ChatSessionsTests|ChatProfilesTests'` passed 26 tests. `scripts/build-app.sh` built the bundle with ad-hoc signing because the local signing identity was absent. In the bundle, restored a scratch layout with Alpha.txt and Beta.txt, selected line 2 in Alpha, and pressed ⌘K. Both context pills appeared. Changing the selection updated Alpha’s line label. Pinned Alpha, dismissed Beta and sent with Fixture. The archived turn contained only the Alpha selection. Relaunched and saw the pin, dismissed Beta and closed its pane with ⌘W, then opened Beta via ⌘L from Alpha’s pane. Beta returned as a suggestion and the next archived message contained both the original Alpha selection and Beta’s text. Removing the pin cleared it from the archive. Quit Pre and verified it exited.
- **Note** — Views without a text snapshot contribute their title. On-device prompts use the existing context budget. This step exercised the fixture adapter.
- **Next** — Resume PLAN step 18 as described in Current state.

## Step 17 follow-up · Escape releases chat focus

- Routed Escape in ChatView through the workspace Escape handler and updated chat help.
- Verified with `scripts/build-app.sh` and `open build/Pre.app`. Pressed ⌘K, typed “draft”, and pressed Esc. Accessibility reported the field changed from focused to unfocused and retained “draft”. Quit Pre and confirmed it exited.
- **Next** — Continue PLAN step 18 from Current state.

## Step 17 follow-up · Add Context file list

- Removed the redundant typing hint below file results in `ChatContextPicker.swift` at the human’s request. Verified its removal with `rg -i 'type to narrow the file list' Sources` (no matches).
- **Next** — Continue PLAN step 18 from Current state.

## Main and reference folder icons · 2026-11-25

- **Request** — Give the main project entry an icon that marks it as the main folder; references take the plain folder icon.
- **Changes** — `SmartEntry.Kind.symbolName` in `Sources/Pre/SmartEntrySidebar.swift`: `.mainFolder` → `square.grid.2x2` (tried `shippingbox` first; human found it a poor fit), `.referenceFolder` → `folder` (was `books.vertical`). Both have `.fill` variants for open entries.
- **Verified** — `scripts/build-app.sh`, then `open build/Pre.app --args -PreSidebarFixture overflow` and a cropped capture: `pre` shows the 2×2 grid, `swift-syntax` the folder. Quit Pre.
- **Needs human check** — The filled grid when the main folder is open in a view; whether the grid reads as "main project" (other candidates: `folder.badge.person.crop`, `macwindow`).
- **Next** — Resume PLAN step 18 as described in Current state.

## Single-click files in Projects · 2026-11-25

- **Request** — Apply Icons’ single-click file opening throughout the explorer.
- **Changes** — List, Columns and Outline in `Sources/Pre/FileExplorer.swift` use the shared pointer’s release action. Removed its obsolete double-click hook in `SmartEntrySidebar.swift` and updated workspace Help and the native-editor drag reference.
- **Verified** — Ran `scripts/build-app.sh`, opened a scratch folder in the signed bundle, and sent one mouse-down/up to sample.txt in each of Columns, List, Outline and Icons. Each showed the file’s contents in the editor accessibility text area. Used Back between checks.
- **Note** — Selection happens on press and opening on release. Dragging crosses the existing threshold and clears the pending click. Drag-to-split was not re-exercised in this step.
- **Next** — Resume PLAN step 18 as described in Current state.

## Drag files from Projects into splits · 2026-11-25

- **Request** — In the file explorer, allow dragging to open in split view like in the sidebar.
- **Changes** — `Sources/Pre/FileExplorer.swift`: file rows in all four modes get `fileEntryDrag`, which overlays `EntryDragPointer` with a `file:` entry (folders don't drag). `Sources/Pre/SmartEntrySidebar.swift`: `EntryDragPointer` gains `press` (select on mouse-down) and `doubleClick` hooks, since the overlay takes the List's left presses. `Sources/Pre/WorkspaceWindow.swift`: `drop(entryID:)` falls back to `droppedFile(id:)`, which lists a not-yet-listed file as a recent file. Help: `docs/help/01-workspaces.md`. Skill: `references/splits-and-drag.md` (why not SwiftUI `onDrag`).
- **Verified** — In `build/Pre.app` on this repo (Projects in Columns mode, below DESIGN.md): `swift scripts/pointer.swift drag 274 908 1534 311` dragged AGENTS.md onto DESIGN.md's right edge, which split into DESIGN.md | AGENTS.md, and the sidebar showed AGENTS.md focused. A single click on a row selected it (AX `AXSelectedRows`). A synthetic double-click on CLAUDE.md opened it and selected it.
- **Untested** — Outline and Icons modes, and the context menu on rows (a right-click passes through the drag view by design).
- **Needs human check** — A real trackpad drag from each explorer mode, and that keyboard selection and the List's row highlight still feel normal.

## Terminal selections as chat context · 2026-11-25

- **Request** — Commit the context menus, then suggest terminal selections as chat context like editor selections, with a very short preview.
- **Changes** — Committed context menus as `920d5a0`. `PreTerminalView` reports selection changes and exposes `selectedText`. `observeChatSelection` in `TerminalsUI.swift` (used for terminals and tasks) refreshes chat composers and `lastChatSelection`. `ChatSuggestions.swift` suggests a `.selection` attachment for a terminal or build with selected text. Its title is the view's name plus `ChatAttachment.preview` (first line, 12 characters, quoted). The context menu's selection actions use the same attachment. Updated the Chats guide and the agent-sessions skill.
- **Verified** — `scripts/test.sh --filter 'ChatAttachmentPreviewTests|ChatSessionsTests'` passed 17 tests. `scripts/build-app.sh` built the bundle. In `build/Pre.app` with `/tmp/pre-ctx`, I placed a zsh terminal beside a chat and drag-selected echoed text. An unpinned pill `zsh · “t build --co…”` appeared. Clicking to clear the selection reverted it to the `zsh` view pill. After reselecting, I focused the composer and sent a message. The archived user turn carried a `selection` attachment containing only the selected text. Quit Pre and verified it exited.
- **Needs human check** — Pill feel while drag-selecting. New output in a running terminal clears the selection (SwiftTerm), which drops the pill.
- **Next** — Resume PLAN step 18 as described in Current state.

## Terminal and task context menus · 2026-11-25

- **Request** — Add a context menu to terminals and tasks with relevant commands.
- **Changes** — `PreTerminalView.menu(for:)` in `TerminalController.swift` builds the menu with a new `ActionMenuItem` closure item. It offers Open `path:line` under the pointer, Copy, Paste (while the process runs), Select All, Clear Screen and Clear Scrollback. Terminals add Rerun for an exited command, New Terminal Here in the shell's current folder and Reveal in Finder. Tasks add Stop Task or Rerun Task, Show Problems and Edit Task…. Both add New Chat with Output/Selection and Add to Chat, with a submenu when several chats are active. `outputSelectionChatContext` in `ChatContextPicker.swift` builds the selection attachment. Updated `docs/help/04-terminal-and-tasks.md` and the native-editor driving reference.
- **Verified** — `swift build` and `scripts/build-app.sh` succeeded (ad-hoc signing). In `build/Pre.app` with a scratch folder `/tmp/pre-ctx`, used CGEvent right-clicks and cropped captures to check menus. Right-clicking `a.txt:1` in a zsh terminal showed Open a.txt:1, and choosing it opened a.txt at line 1. Paste was enabled at an idle prompt. A running shell task's menu offered Stop Task, Show Problems and Edit Task…. Stop Task marked the run Stopped, after which the menu offered Rerun Task and disabled Paste. New Chat with Output opened a chat with a pinned “Build · echo” pill. `allowsContextMenuPlugIns = false` removed the system AutoFill item. Quit Pre and verified it exited.
- **Needs human check** — Copy and New Chat with Selection with a real mouse selection. Add to Chat with several chats open (submenu). Context menu inside full-screen mouse-reporting programs (vim, less).
- **Next** — Resume PLAN step 18 as described in Current state.

## Step 17 follow-up · Keep suggesting new selections after a pin · 2026-11-25

- **Request** — Commit the pill styling, then keep suggesting new selections from a file with a pinned excerpt.
- **Changes** — Committed click-to-pin pills as `be7a616`. `ChatSuggestions.swift` compares live selection text against snapshots with the same path and line label. A pinned selection suppresses its duplicate and allows a different selection from that file. Updated the Chats guide and agent-sessions skill.
- **Verified** — `scripts/build-app.sh` built the bundle with ad-hoc signing. In `build/Pre.app`, pinned “alpha” in Example.txt and confirmed the duplicate suggestion disappeared. Selected “next line” on another line and then “beta” on the same line as “alpha”. Both appeared as unpinned suggestions alongside the pin. Sent a Fixture message and checked `.pre/chats/1.json`: “alpha” remained pinned and the user turn carried both “alpha” and “beta”. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 as described in Current state.

## Open external file and folder drops · 2026-11-26

- **Request and changes** — Open files and folders dragged from other apps in the receiving window. `ExternalFileDropTarget.swift` reads the dropped file URLs and uses `WorkspaceWindowModel.openItem`, shared with File › Open…. Updated the workspaces Help topic.
- **Verified** — `scripts/build-app.sh` signed the app. Used Finder and `scripts/pointer.swift drag` to drop a file onto the main area, a folder over its editor, and four selected items onto the sidebar. Accessibility showed the file focused, then the folder explorer in the same single window, then all four entries. Quit Pre and verified exit with `pgrep -x Pre`.
- **Next** — Resume PLAN step 18 per Current state and verify fixture stream replay and the signed-out UI.

## Rename the Open commands · 2026-11-26

- **Request** — Label the current-window action Open… and the workspace action Open Workspace Folder….
- **Changes** — Updated CommandRegistry, the Home button, the workspace guide and the current design and plan.
- **Verified** — Ran `scripts/build-app.sh`. System Events read Open… (⌘O) and Open Workspace Folder… (⇧⌘O) from the signed app’s File menu. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 from Current state.

## Swap the two Open shortcuts · 2026-11-26

- **Request** — Use ⌘O for the current window and ⇧⌘O for a workspace folder.
- **Changes** — Swapped the defaults in CommandRegistry and updated the workspace guide and keyboard-driving instructions.
- **Verified** — Ran `scripts/build-app.sh`. ⇧⌘O opened Main, ⌘O opened External as its focused folder entry with one window, and ⇧⌘O opened Second alongside Main. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 from Current state.

## Shortcut for Open in Current Window · 2026-11-26

- **Request** — Add an intuitive shortcut to Open in Current Window….
- **Changes** — Set ⇧⌘O in CommandRegistry and documented it in the workspaces help topic.
- **Verified** — Ran `scripts/build-app.sh`, opened a scratch workspace, pressed ⇧⌘O and selected an external folder. Accessibility reported one Main window and its main-area.json recorded the folder as both recent and displayed. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 from Current state.

## Explicit Open in Current Window command · 2026-11-26

- **Request** — Give the dynamic-entry action its own explicit name and keep Open Folder… for workspaces.
- **Changes** — Updated the Open Item descriptor in CommandRegistry and the workspaces help topic. File and command search both use the descriptor.
- **Verified** — Ran `scripts/build-app.sh`. In the signed app, used File › Open in Current Window… for an internal and an external folder, then ⌘L → `/open in current window` for files in each. Accessibility reported only the Main window after every selection. Its main-area.json recorded both recentFolders and both recentFiles. Quit Pre.
- **Next** — Resume PLAN step 18 from Current state.

## Open files and folders in the current window · 2026-11-26

- **Request** — Add a searchable Open… command and menu item for internal or external files and folders.
- **Changes** — Registered Open… in CommandRegistry and CommandRouting, added it to WorkspaceCommands, and extended the WorkspaceRegistry picker to accept either kind. Reuses the existing file and folder entries. Updated the workspaces help topic.
- **Verified** — `scripts/build-app.sh` built and signed Pre. In the bundled app, File › Open… opened one internal and one external file and folder each in the same workspace. Its `.pre/main-area.json` contained both file paths in recentFiles and both folder paths in recentFolders. ⌘L → `/open` showed Open… in the File category.
- **Note** — ⌘O still opens a main folder. Open… has no default shortcut.
- **Next** — Resume PLAN step 18 from Current state.

## Folder drops into the sidebar · 2026-11-26

- **Request** — Commit file drops, then support the same two sidebar drop zones for folders.
- **Changes** — File drops committed as `1a3f629`. SmartEntrySidebar, SwipeController and WorkspaceWindow now use the same drop handling for file and folder IDs. Subfolders become recent folder entries, and main and reference folders reuse their existing entries. Updated the workspaces help topic.
- **Verified** — `scripts/build-app.sh` signed the app. Five folder, ordering and insertion tests passed with `scripts/test.sh --skip-build --filter 'FolderEntryTests|droppedFileLeadsUntilNextActivity|reorderTargetResolvesSlotsGapsBoundariesAndNoOps'`. In the bundled app, dragged Alpha before Chat to pin it, Beta into empty lower space, Alpha onto Beta to unpin it, and Beta onto Alpha. Accessibility confirmed each pin state and row order. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 from Current state.

## File drops into the sidebar · 2026-11-26

- **Request** — Pin a file at a precise location or drop anywhere below the pins to lead the dynamic list temporarily.
- **Changes** — Extended the sidebar drag destination and insertion geometry in SmartEntrySidebar and SwipeController. WorkspaceWindow records the file and updates pins or dynamic activity. DynamicSidebarOrder gives the drop priority until the next activity. Updated the workspaces help topic.
- **Verified** — `scripts/build-app.sh` built the signed app. The parallel test run stalled, then `scripts/test.sh --skip-build --no-parallel` passed all 412 tests. In the bundled app, dragged Alpha.swift from Projects before Chat and Beta.swift into empty lower space. Accessibility and main-area.json confirmed the pin slot and recent file. Dragging Alpha onto the Beta row unpinned Alpha and placed it first. Clicking Beta in Projects moved Beta ahead of Alpha. Quit Pre and verified it exited.
- **Next** — Resume PLAN step 18 from Current state.

## Search all registered window commands · 2026-11-26

- **Request** — Make Add Reference Folder searchable through a general rule.
- **Changes** — The unified input enumerates the command registry, supplements it with native menu actions, and shares command availability and dispatch with window menus in `CommandRouting.swift`. Intent suggestions consume the same catalog. The input restores focus before execution. Updated `docs/help/03-unified-input.md`.
- **Verified** — `scripts/test.sh` passed 411 tests and `scripts/build-app.sh` produced the signed app. In Home, ⌘L → `/add reference` had no command row. ⌘L → `/open folder` opened a temporary main folder. The same reference query then showed one File result. Return opened the picker, choosing Reference opened its explorer, and its path appeared in the main folder’s `.pre/references.json`. Quit Pre and verified `pgrep -x Pre` returned no process.
- **Note** — Command availability is rechecked on execution. The UI check covered folder commands. Other commands were not individually exercised.
- **Next** — Resume PLAN step 18 from Current state.

## Explorer popup next to the click · 2026-11-26

- **Request** — Option 1 from the follow-up: explorer "Open as Popup" opens next to the right-clicked point (roomier side), not beside the whole explorer pane. Find and Changes keep the beside-the-view rule.
- **Changes** — `PopupPlacement.besidePointerFrame` in `Sources/EditorCore/PopupPlacement.swift`: the near edge sits 16 pt from the click on the roomier side and narrows to fit that side (420 pt minimum). If neither side fits, it centres on the click; vertically it centres on the click, as before. `Popup.Origin.pointer(source:)` and `viewOrigin(besidePointer:)` in `SwipeController.swift`. `WorkspaceWindowModel.presentPointerPopup`, used by both explorer "Open as Popup" items (`FileExplorer.swift`). Help: `docs/help/01-workspaces.md`. Skill: `references/sidebar-swipes-popups.md`. Tests: `PopupBesidePointerPlacementTests`.
- **Verified** — `scripts/test.sh --filter Popup` passed 32 tests. In `build/Pre.app -PreSwipeDebug YES` with a full-width Columns explorer on this repo: `docs` › right-click `syntax.md` at (500, 162) › Down Down Return logged `point=(500.0, 162.0)`. The capture showed the popup's left edge at about x 516 and its header at the row's height. Before the change, a full-width pane gave a centred popup. Quit Pre and verified it exited.
- **Untested** — The left-of-click case in the app (only covered by unit tests); Outline and Icons modes.
- **Needs human check** — Whether the popup covering columns to the right of the click feels right.
- **Next** — Resume PLAN step 18 as described in Current state.

## Predictable Open as Popup placement · 2026-11-25

- **Request** — In the file explorer, the popup from right-click › Open as Popup should appear in a more predictable place.
- **Changes** — `SwipeController.viewOrigin` in `Sources/Pre/SwipeController.swift` used the pointer when the menu item was chosen. That position depended on where the menu opened and which item was clicked. A keyboard choice fell back to the centered command position. Now the swipe monitor records the last right-click or Control-click in the window (`contextClick`). `NSMenu` begin and end tracking observers keep that point for the menu it opened (`contextMenuClick`, valid until 1 s after the menu closes). Popups opened from those menu actions are placed beside the view, level with the clicked row. This covers Projects, Find and Changes "Open as Popup". `SwipeDebug` logs `viewOrigin` points. Help: `docs/help/01-workspaces.md`.
- **Verified** — In `build/Pre.app -PreSwipeDebug YES` on this repo, in Columns mode: right-clicking `PLAN.md`, then Down Down Return logged `point=(990.0, 505.0)`, the clicked row; before the change it logged `point=nil` (command placement). Right-clicking `.gitignore` and clicking the menu item logged `point=(990.0, 330.0)`. The capture showed the popup left of the explorer, clamped at the top. Quit Pre and verified it exited.
- **Note** — A context-menu action reaches `currentEvent` as an in-window `keyUp` (keyboard) or an out-of-window `leftMouseUp` (click). Neither can be used to tell where the menu came from, so the code uses the menu tracking notifications.
- **Needs human check** — Whether level-with-row beside the view feels right for rows near the bottom of a tall window.
- **Next** — Resume PLAN step 18 as described in Current state.

## Folder entries · 2026-11-25

- **Request** — Add a "Folder" entry type that works like a reference folder. It opens by dragging from the explorer, right-click › Open, or commands. It is dynamic like files, with 3 visible by default.
- **Changes** — `SmartEntry.folder(_:relativeTo:)` and `Kind.showsExplorer` in `Sources/EditorCore/SmartEntry.swift` (reuses the unused `.folder` kind and the `folder:<path>` ID). Explorer key scope covers `.folder` (`Keybindings.swift`). New setting `sidebar.visibleRecentFolders` (default 3) is the `.folders` group limit in `SidebarCloseUI.swift`. `MainAreaStore.File.recentFolders` is optional, so the version is unchanged. App: `openFolder(_:)` / `folderEntry(_:)` in `WorkspaceWindow.swift` (main/reference paths open their own entry). Folders live in `recentFiles`, with drop, restore, save and rename support, and are hidden from the list when the path is the main folder or a reference. Explorer folder rows get the drag overlay plus Open / Open as Popup (`FileExplorer.swift`). In Outline mode, a folder row click toggles it because the overlay covers the chevron. The unified input lists folders as `path/` (`QuickOpenFile.collect(_:folders:)`). Views that showed only main/reference explorers now check `showsExplorer`. Help: `docs/help/01-workspaces.md`. Skill: `references/splits-and-drag.md`. Tests: `Tests/EditorCoreTests/FolderEntryTests.swift`.
- **Verified** — `scripts/test.sh --filter 'FolderEntryTests|SidebarCloseTests|SidebarPinsTests|DynamicSidebarOrderTests|MainAreaStateTests|SettingsTests'` passed 67 tests. In `build/Pre.app` on `/tmp/pre-folder` (Columns mode): right-click `alpha` › Open showed a dynamic `alpha` entry with its explorer. `pointer.swift drag` of `beta` to the right edge split `pre-folder | beta`. ⌘L `gamma/` Return opened gamma. Right-click `delta` › Open left `delta, gamma, beta` in the sidebar, with alpha over the limit; `main-area.json` had `recentFolders` with all 4. Quit and reopen restored `delta` in its view and the same 3 rows. Quit Pre and verified it exited.
- **Note** — While the sidebar holds keyboard focus, its order is held (`heldSidebarOrder`). A folder opened from the explorer's context menu right after a sidebar click doesn't appear until focus leaves the sidebar, and files behave the same way.
- **Untested** — Outline and Icons modes for folder drag/click, renaming an opened folder on disk, a folder entry whose path later becomes a reference.
- **Fix (human: setting not showing)** — Settings › General › Sidebar lists its limit rows by hand in `generalSections` (`SettingsView.swift`), so the schema descriptor alone didn't show it. Added a `Visible Recent Folders` stepper (−1…20) and updated `docs/help/06-settings.md`; the native-editor skill now says new dynamic categories need that row too. Verified with System Events in `build/Pre.app`: ⌘, showed `Visible Recent Folders` with `3 folders`. Quit Pre.
- **Needs human check** — Outline row click now toggling folders (was select-only, with double-click to toggle); a real trackpad folder drag.
- **Next** — Resume PLAN step 18 as described in Current state.

## Location after outside files in the sidebar · 2026-11-25

- **Request** — Mark sidebar files that aren't from the project folder; chose the parent location after the name (like terminals' `· ~/pre`) over a gear badge or a color (color is reserved for state, DESIGN.md).
- **Changes** — `SmartEntry.outsideLocation(of:folders:home:)` in `Sources/EditorCore/SmartEntry.swift` returns the parent folder with `~` when a file is outside the main and every reference folder. `SmartEntryRow.inlineDetail` in `Sources/Pre/SmartEntrySidebar.swift` shows it for `.file` entries; also in the tooltip and accessibility label. Tests: `OutsideLocationTests` in `Tests/EditorCoreTests/WindowFoldersTests.swift`. Help: `docs/help/01-workspaces.md`.
- **Verified** — `scripts/test.sh --filter OutsideLocationTests` passed 2 tests. In `build/Pre.app` with this repo (+ reference `paperi`), Tasks › Edit Global Tasks… opened `~/Library/Application Support/Pre/tasks.json`; its row read `tasks.json …ort/Pre` (head truncation) and repo/reference files showed nothing extra. Deleted the global tasks.json the check created; quit Pre.
- **Fix (human couldn't see it)** — A long file name has layout priority, so the location was squeezed to zero width (`tasks.json` only worked because its name is short; the earlier "restore" theory was wrong). The location now has a 64 pt minimum width for files; `THIRD_PARTY_NOTICES.md` from a removed reference reads `THI….md …ts/paperi`.
- **Scope change (human)** — Anything outside the main folder is external: reference folder rows show their parent (`blender · ~/Documents`) and their files show their folder (`parts_a…sis.json …s/blender`); verified in `build/Pre.app` after ⌘O on this repo with reference `blender`.
- **Note** — Only the main folder counts as inside. Unified log shows nothing from Pre, so I used a temporary file log in `/tmp` (removed).
- **Needs human check** — Whether the truncated name plus location reads well; an alternative is showing only the parent folder name inline (full path stays in the tooltip).
- **Next** — Resume PLAN step 18 as described in Current state.

## Drop highlight for external files · 2026-11-26

- **Request and changes** — Show visual feedback while dragging files or folders from another app over a window. `ExternalFileDropTarget.swift` draws a tinted accent outline with a centered “Drop to open in this window” badge while an external copy drag is over the window, clearing it on exit, end and drop. Updated the workspaces Help topic.
- **Verified** — `scripts/build-app.sh` signed the app. With the `minimal` fixture, held a Finder drag of DropMe.txt over the window (`scripts/pointer.swift drag … --no-up`) and the capture showed the outline and badge. Releasing opened DropMe.txt in the editor with no highlight left. Quit Pre and verified exit.
- **Needs human check** — Highlight look in light mode; the outline’s 12 pt corners sit inside the window’s larger corner radius. Dragging out of the window without dropping (should clear) was not exercised.
- **Next** — Resume PLAN step 18 per Current state and verify fixture stream replay and the signed-out UI.

## Open workspace folders from the app icon · 2026-11-26

- **Request and changes** — Committed window drops as `7b299b7`. Declared `public.folder` in Info.plist and routed app-open events through the workspace registry using the scene action from PreApp. Updated the workspaces Help topic.
- **Verified** — `scripts/build-app.sh` signed the bundle. Dragged Workspace A in Finder onto the closed app’s icon and saw a single Workspace A window. Used `open -a "$PWD/build/Pre.app" "$d/Workspace B"` and then Workspace A. Accessibility showed B and A, then A and B. Launch Services reported the icon accepts a folder and declines Example.txt. Explicitly sending that file left the workspace showing. Quit Pre and verified exit.
- **Note** — The app is an alternate folder handler. The open-event handler checks the content type independently.
- **Next** — Resume PLAN step 18 per Current state and verify fixture stream replay and the signed-out UI.

## Show new commits and other entries before the AFM re-rank · 2026-11-26

- **Request and changes** — Apply the same rule to commit history and other entry types. In `DynamicSidebarOrder.sorted`, an entry missing from `preferredOrder` that has activity (opened or created: files, folders, terminals, chats, task runs) ranks first. One without activity (a new commit) takes its group's best listed place minus 0.5, so it neither sinks nor moves the group. Commits keep newest-first order within their group (`commitRank`), as past terminals already did. Closing a terminal calls `WorkspaceIntelligenceState.transferBoost` so the past terminal keeps the terminal's boosted slot. Past chats keep their ID, so they need nothing. Help: on-device intelligence topic.
- **Verified** — `swift build` passed. `timeout 400 scripts/test.sh --filter "newlyOpenedEntriesSkipStaleBoost|newCommitTakesGroupPlace|dynamicSidebarOrder|DynamicSidebarOrderTests|curated|Curated|SidebarBoost"`: 10 tests passed. The app path was not exercised.
- **Needs human check** — With the model on, commit (or pull) and close a terminal: the new commit should be at the top of Commits, and the past terminal where the terminal was.
- **Next** — Resume PLAN step 18 per Current state.

## Show opened files before the AFM re-rank · 2026-11-26

- **Request and changes** — Opened files and folders should show in the sidebar right away instead of waiting for the AFM smart boost (unless pinned). `DynamicSidebarOrder.sorted` now ranks entries missing from `preferredOrder` ahead of listed ones (by recency), including for visible-row limits, which previously cut them. `WorkspaceIntelligenceState.promoteOpened` drops a just-opened ID from the boosted and pending orders; called from `openFile`, `openFolder`, explorer drags into the main area, and explorer Open as Popup. Help: on-device intelligence topic.
- **Verified** — `swift build` passed. `scripts/test.sh --filter "newlyOpenedEntriesSkipStaleBoost|dynamicSidebarOrder|DynamicSidebarOrderTests"`: 8 tests passed. The full suite hung with no output and was killed after 30 min (not investigated). The app path was not exercised.
- **Needs human check** — With the model on, open a file from Projects while a boost is applied: it should appear at the top at once, then may move when the boost re-runs.
- **Note** — While the sidebar is held (pointer/focus inside), new entries still go last per the held order, so rows don't move under the user.
- **Next** — Resume PLAN step 18 per Current state.

## Gear folder icon for reference folders · 2026-11-26

- **Request** — Give reference folders a folder-with-gear icon so they read differently from plain (dynamic) folder entries.
- **Changes** — `SmartEntry.Kind.symbolName` in `Sources/Pre/SmartEntrySidebar.swift`: `.referenceFolder` is now `folder.badge.gearshape` (`.symbolVariant(.fill)` resolves the in-view fill). Help: `docs/help/01-workspaces.md`.
- **Verified** — `scripts/build-app.sh`, then `open build/Pre.app --args -PreSidebarFixture overflow`; the `swift-syntax` reference row showed the gear-badged folder. Quit Pre and verified it exited.
- **Untested** — The filled variant while the reference is open in a view.
- **Next** — Resume PLAN step 18 as described in Current state.

## Go › Restore Default Entries · 2026-11-26

- **Request and changes** — New Go menu item (last, after the entry list) that shows hidden built-in persistent entries again, re-pins unpinned ones and drops the custom persistent order; user-pinned entries stay pinned (and hidden if hidden). `EditorCommand.restoreDefaultEntries` (so ⌘L finds it), `SidebarPins.resetToDefaults()`, `SidebarClose.unhide(where:)`, `WorkspaceWindowModel.restoreDefaultEntries()` / `canRestoreDefaultEntries` in `WorkspaceWindow.swift`. Help: workspaces topic.
- **Verified** — `swift build` passed; `scripts/test.sh --filter SidebarPinsTests` 12 passed (new `resetToDefaultsRepinsBuiltInEntriesAndKeepsUserPins`). In `build/Pre.app` (`-PreSidebarFixture overflow`): item disabled at start; Go › pre then Workspace › Close or Hide Entry hid it and enabled the item; choosing it brought `pre` back at the top and disabled the item.
- **Note** — "Built-in" means `rawEntry(id:).isPersistent`; enabled whenever any unpinned/order override exists, even if the custom order equals the default. Not undoable with ⌘Z.
- **Next** — Resume PLAN step 18 per Current state.

## Trim the sidebar context menu · 2026-11-26

- **Request and changes** — Remove context-menu operations that are clearly easier another way. Sidebar rows (`SmartEntrySidebar.swift`) drop Open (click), Show Changes (badge), Open to the Right/Left/Above/Below (drag to an edge), Pin/Unpin (pin button) and Move Up/Down (drag); the unused reorder plumbing and `open(splitting:)` went too. Projects drops Open for files (click opens); folders keep Open since a click browses into them. Commands stay in the menu bar / ⌘L. Help: workspaces topic.
- **Verified** — `swift build` passed. In `build/Pre.app` (`-PreSidebarFixture minimal`), right-clicking Home showed only Open as Popup and Hide.
- **Note** — Kept on purpose: Open as Popup and Peek Changes (swipe is trackpad-only), Close/Hide, and Find results' split items (Find rows aren't draggable).
- **Next** — Resume PLAN step 18 per Current state.

## Trim the editor's context menu · 2026-11-26

- **Request and changes** — Remove system menus (Font, Writing Tools/Rewrite, AutoFill, etc.) from the context menu. `EditorTextView.menu(for:)` (`Sources/Pre/FileBuffer.swift`) now builds a fresh `NSMenu` instead of extending NSTextView's default: New Chat with Selection/File, Add to Chat, separator, Cut, Copy, Paste. `automaticallyInsertsWritingToolsItems = false` and `allowsContextMenuPlugIns = false` stop AppKit adding Writing Tools and Services. Help: editing topic.
- **Verified** — `swift build` and `scripts/build-app.sh` passed. In `build/Pre.app`, opened `Package.swift`, posted a right-click in the text, and read the menu with System Events: exactly New Chat with File, Add to Chat, separator, Cut, Copy, Paste (no AutoFill/Font/Writing Tools).
- **Note** — Only the editor text view changed. Terminal/task views already build their own menu; single-line text fields (unified input, Find, rename) still show the system field menu.
- **Next** — Resume PLAN step 18 per Current state.

## Step 18b: Claude approvals in the chat (fixture-verified) · 2026-11-26

- **Request** — Commit 18a (`3b62301`) and proceed.
- **Changes** — `ProcessRunner`: `ProcessRequest.keepsStdinOpen`, `ProcessRun.writeStdin(_:)`/`closeStdin()` (`StdinWriter`, a serial queue; holds writes until launch; closed on exit). `ChatTurnControl` + `ChatAdapter.stream(_:control:)` (default forwards to `stream(_:)`). `ClaudeChatAdapter.interactiveApprovals` (`agent.claude.interactiveApprovals`, default on): host-prompt args, initialize + user message on stdin, answers as `control_response`, stdin closed after `result`/failure. App: `chatControls`, `answerChatApproval` (adds an Allowed/Denied notice), approval card with Deny / Allow (no Return shortcut, on purpose), and the empty-state text describes approvals. `fake-claude.sh` interactive mode. Help: chats topic.
- **Verified** — `timeout 300 scripts/test.sh --filter "ClaudeChatAdapterTests|ProcessRunnerTests|ChatSessionsTests"` 44 passed, plus the new `keptOpenStdinTakesWritesUntilClosed`. The new adapter tests answer the recorded `can_use_tool` with deny and allow and check the stdin lines, the badge and that the stream ends. In `build/Pre.app` (`-PreSettingsPath`, binary = wrapper replaying `claude-permission-request.jsonl` with a 0.3 s delay): the card "Run this command? echo hello-perm" with Deny/Allow, a needs-you badge and Working…. A CGEvent click on Allow added "Allowed Bash…", the reply finished and the fake process exited. A CGEvent click on 18a's **Sign In…** opened a terminal running `fake-claude.sh auth login`.
- **Untested** — Everything live: real Claude 2.1.329 accepting initialize + message without waiting, real allow/deny, follow-up `--resume` in host mode, stop, and sign-in.
- **Next** — The confirmed live run (Current state).

## Step 18a: Claude Code chat adapter (one-shot, resume, sign-in) · 2026-11-26

- **Request** — Proceed with the next PLAN step (18, Claude adapter). Done here as part 18a; host-answered approvals are 18b.
- **Changes** — `Sources/EditorCore/ClaudeChatAdapter.swift`: `ClaudeChatAdapter` (one `claude -p --output-format stream-json --verbose --include-partial-messages --permission-prompts none --permission-mode <setting>` run per turn via `ProcessRunner.startRaw` + login-shell env, cwd = main folder, `--add-dir` per reference folder, `--resume <agentSessionID>`, prompt after `--`; edit paths relativized; launch failure → new `AgentFailureKind.missingExecutable`) and `AgentPromptBuilder` (profile instructions + earlier turns only when not resuming; attachments bounded to 200 KB; Help passage text). `ChatProvider.claude`, built-in **Claude** profile, `ChatTurnRequest.resumeSessionID`, `ChatSession.agentSessionID` (set from `sessionStarted` for CLI providers), `ChatArchive` v3 saves it. App (`ChatsUI.swift`): `chatAdapter(for: .claude)` from `agent.claude.binary/model/permissionMode/effort`; `UnavailableChatAdapter` without a main folder; empty-state permission description in ordinary language; **Sign In…** (runs `<binary> auth login` via `runInTerminal`) and **Agent Settings…** rows under a failed turn. Fixture CLI `Tests/EditorCoreTests/Fixtures/AgentSpike/fake-claude.sh`. Help: chats topic; TEMPORARY lists the fake script.
- **Verified** — `timeout 300 scripts/test.sh --filter "ClaudeChatAdapterTests|ChatArchiveTests|ChatProfilesTests|ChatSessionsTests"`: 35 passed (new suite replays `claude-edit-and-resume.jsonl` through the real adapter + runner into a transcript, checks the args incl. `--resume` on the follow-up, signed-out, missing binary, stop, prompt, archive). In `build/Pre.app` with `-PreSettingsPath /tmp/pre-claude-check/settings.json` (`agent.claude.binary` = fake script, `agent.chatProfile` = Claude) on `/tmp/pre-claude-check/ws`: ⌘K, "Hello Claude", Return → notice "Not logged in · Please run /login", red failed badge, "Not signed in to Claude Code" row with **Sign In…**; `.pre/chats/1.json` is v3 with `agentSessionID`. No real `claude` was run.
- **Untested** — Clicking **Sign In…** (System Events `click at` hit the enclosing group; no terminal appeared), the missing-binary row in the app, and any live Claude run.
- **Next** — Step 18b per Current state.

## Step 18c: model picker and thinking-effort slider · 2026-11-26

- **Request** — Add a separate model picker with a thinking-effort slider, and let profiles set defaults through settings.
- **Changes** — `Sources/EditorCore/AgentModels.swift` (`AgentModelOption`, the alias fallback, `AgentModelChoice.resolve`/`option`). `AgentEvent.modelsReported`, parsed from Claude's initialize `control_response`. `ChatProfile.model/effort` (in settings `"model"`, `"effort"`). `ChatSession.model/effort`, set by `select(profile)` when the profile has them and saved in the archive (optional fields, still v3). `ChatTurnRequest.model/effort`. `ClaudeChatAdapter` resolves chat → profile → `agent.claude.model/effort`. App (`ChatsUI.swift`): `AgentModelStore`, `ChatModelPicker` button + `ChatModelPopover` (model list with the CLI's descriptions, `Slider` over Default + the model's levels), `chatModel(_:)`. Settings › Chat Profiles: default model field and effort menu for CLI providers. PLAN row 18c, chats help topic, skill.
- **Verified** — `timeout 300 scripts/test.sh --filter "ClaudeChatAdapterTests|ChatProfilesTests|ChatArchiveTests|ChatSessionsTests|AgentEventModelTests"`: 58 passed (live model list: Fable 5.2 with low…max, Haiku 4.5 none; precedence and `"default"` sending no flag; profile round-trip; archive). The init-cancel test now expects `modelsReported` first. In `build/Pre.app` with the fake CLI replaying `claude-live-resume.jsonl`: the first turn stored the catalog and sent no `--model`, and the button read "Default (recommended)". The popover listed Default/Opus 5.5/Sonnet 5.5/Fable 5.2/Haiku 5.5/… with the slider. CGEvent clicks on Fable 5.2 and the slider, then a send, gave `--model fable --effort medium --resume …`, and the chat file saved model/effort.
- **Untested** — Exact slider stop: the estimated click landed on Medium, not High. Also the light-mode look, keyboard use of the popover, and the Settings profile model fields in the app.
- **Next** — Step 19 per Current state.

## Step 18 live check: Claude Code through Pre · 2026-11-26

- **Request** — Commit 18b and proceed. The human confirmed (two buttons) one live run, then 3 more turns after a fix.
- **Found and fixed** — Live turn 1 showed `--permission-prompts host` alone doesn't route prompts. Both actions were denied with `system` `permission_denied`. The CLI's own help text (read offline with `strings`, without running it) says host means "the SDK host or --permission-prompt-tool", so `ClaudeLaunchOptions` now adds `--permission-prompt-tool stdio`. Tool, approval and denial paths are relativized against the symlink-resolved folder too.
- **Verified live** (`claude 2.1.329` via a logging wrapper; `build/Pre.app -PreSettingsPath /tmp/pre-claude-live/settings.json`, folder `/tmp/pre-claude-live/ws`): Pre sent initialize and the message together and the CLI accepted them. Claude asked "Edit hello.txt", the card showed, a CGEvent click on Allow went through, and `hello.txt` became hello/world/live. The CLI exited after `result`. The follow-up ran with `--resume 1c1cd6…` and remembered the edit. Fixtures: `claude-live-host-without-prompt-tool.jsonl`, `claude-live-approval-edit.jsonl/.stdin`, `claude-live-resume.jsonl/.stdin` (scrubbed). `timeout 300 scripts/test.sh --filter ClaudeChatAdapterTests`: 11 passed, including the live replays.
- **Not exercised live** — Stop: the 200-line count finished before ⌘. arrived. It's covered by the step 8 live SIGTERM fixture and `stoppingTheConsumerEndsTheRunAsStopped`. Also not live: Deny, command approvals (`echo hi` was allowed by Claude's own rules) and a real sign-in.
- **Note** — Pre runs `<claude binary> --version` at every launch (`AppEnvironmentStore.refreshTools`). The human ruled local commands like this fine (2026-11-26), and AGENTS.md now says so.
- **Next** — Step 19 per Current state.

## Composer order: + before the field, model before profile · 2026-11-26

- **Request** — Never leave empty space in the UI. The fixed-width model button left a gap before the profile menu. Move + to the left of the input and swap the model and profile.
- **Changes** — `ChatView` (`Sources/Pre/ChatsUI.swift`): `addContextButton` now comes before the message field. `composerActions` is model picker, profile menu, Stop, Send. The model label stays right-aligned in its fixed width, so the spare room borders the flexible field.
- **Verified** — `scripts/build-app.sh`. In `build/Pre.app` (fake CLI settings), ⌘K Claude chat, cropped captures of the composer row: "⊕ Message … Default (recommended) Claude ⌄ ↑" with no gap.
- **Note** — General rule (human): never leave visible empty space between controls. Put spare width next to flexible elements.
- **Next** — Step 19 per Current state.

## Model button keeps its width while the effort changes · 2026-11-26

- **Request** — Moving the effort slider shifted the composer toolbar and the popover, because the button label changed width. Only the slider should move.
- **Changes** — `ChatModelPicker` (`Sources/Pre/ChatsUI.swift`) puts hidden copies of every label for the current model (no effort plus each level) under the visible one, so the button is always as wide as the widest. `ChatModelPicker.label/labels`.
- **Verified** — `swift build`, `scripts/build-app.sh`. In `build/Pre.app` with the popover open, CGEvent clicks set the slider to Medium and then High. `screencapture -R` of the composer row both times: the Claude menu and the popover arrow were at the same x, and only the trailing-aligned text changed.
- **Note** — The width still changes when the model changes. That's expected because the popover's model list stays in place. SwiftUI composer buttons aren't in the AX tree either, so measure with cropped captures.
- **Next** — Step 19 per Current state.
