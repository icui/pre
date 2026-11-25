# Implementation handoff

## Current state

About 3 KB: what the next agent needs today. Durable findings go in `.agents/skills`, decided design in DESIGN.md, history in the log and `docs/archive/HANDOFF.md`.

- **Done** — Steps 1–14 (including 13b scoped shortcuts and terminal archive). Plan order: core editor (9–15), then AFM3 (16), then agents (17–20). Private repo `icui/pre` (`origin`, SSH).
- **Terminal & Archive** — SwiftTerm 1.18.0 vendored in `Vendor/SwiftTerm` (local `waitpid` fix). `⌘J`/`⌃\`` toggles last terminal; `⌃⇧\`` opens a new one; persistent `terminal` launcher shows while none runs. Go › Terminal restores a hidden launcher on the first selection. `$ <cmd>` and `runInTerminal` run command terminals (`Exited` + Rerun). Past terminals archive to `.pre/terminal-history.json` (64 KiB cap, retention default 20 in Settings › Environment).
- **Tasks & Problems** — JSONC task files at `<mainFolder>/.pre/tasks.json` (workspace, ignored by `.pre/.gitignore`) and `~/Library/Application Support/Pre/tasks.json` (global; `-PreTasksPath` override for tests), live-reloaded via `FolderWatcher`. Configured workspace tasks appear by default as persistent `task:<label>` build entries (clicking opens `ConfiguredTaskReadyView` with command, Run, Edit Task…, and Open tasks.json; trailing quick Run/Stop button runs or stops in place without duplicating rows; concurrent runs spawn ad-hoc `build:N` entries). When `.pre/tasks.json` is absent or has 0 workspace tasks, a persistent `Configure Build` entry (`configure-build`, `.tasksEditor`) opens the GUI `tasks.json` editor (`TasksEditorView`, also via `Tasks › Configure Tasks…`) with `Workspace | Global` scope switcher and direct raw JSON editing (`Open JSON` / `Edit tasks.json Directly`). Runs support Stop (process-group `SIGTERM`→`SIGKILL`), Rerun, single-click `path:line[:column]` links, window Problems (`⇧⌘M` with All/Errors/Warnings capsule, agent `problemsSnapshot`), and `BuildErrorSignal` for step 16. `.pre/tasks.json` in this repo defines `Build Pre` and `Test EditorCore`.
- **Next** — Begin PLAN step 14b (Tests) with the `build-tasks`, `process-runner`, and `native-editor` skills: extend `.pre/tasks.json` and the GUI tasks editor for user-configured test targets (including optional single-test filter template and output format such as Swift Testing / XCTest, TAP, JUnit XML, or generic line output; no bundled toolchains or project-type detection), add a persistent `Tests` smart entry/view listing suites and cases with pass/fail/skipped status, duration, per-test output, Run All / Rerun Failed / Run Single Test / Stop, jump to failing `file:line`, Problems integration, step 16 ranking signals, and a structured snapshot for coding agents.
- **Agent CLI policy** — Never send automated prompts through the user's `claude`/`codex` CLIs. Use `--help`/`--version`, schemas and fixtures; live runs are the human's.
- **Verification budget** — Keep builds in `build/Pre.app`; installation requires an explicit request. Numbers before pictures, cropped captures, three build-and-look rounds then ask (native-editor skill). Quit Pre before `open build/Pre.app` and at the end of every task.
- **Decisions to keep** — Sidebar icons gray; color means state only. Springs have bounce 0; card content never scales above 1; zoom-ins use Core Animation. Popups open by origin (row, command → upper third, in-view → beside the source) with a fade and 96% zoom. Left swipe latches Hide (Remove for a reference, Terminate for a busy terminal, Stop for a running build). Input box in the title bar (Just type, ⌘L fallback; ⌘K is terminal Clear Screen only; `:` or a bare number for Go to Line; `$` run; Esc via `WorkspaceWindowModel.escape()`). One window per main folder; `.pre/references.json`, `.pre/main-area.json` (v1). Editor is TextKit 1 with `LineNumberGutter`. Bundle ID `dev.ccui.pre`, identity "Pre Local Signing", target macOS 26.
- **Toolchain** — macOS 27.2.1, Command Line Tools, Swift 6.4.2, SDK 27.2. No `@State`, `@Entry`, `#Preview`, SwiftPM plugins or Metal (native-editor skill).
- **Open questions** — DESIGN.md Open questions.

**Needs human check (carried forward; details in the log entries)**
- Tasks (step 14): trackpad left-swipe Stop/Hide confirmation on builds, hover states on the sidebar trailing quick Run/Stop button, GUI `tasks.json` editor (`TasksEditorView`) and `ConfiguredTaskReadyView` polish in light/dark mode, and hover pointing-hand cursor over wrapped `path:line:column` links.
- Terminal: typing, IME, `vim`/`top`, resize, copy, VoiceOver, light mode, no left inset, caret after exit, archive transcript selection.
- Find (step 12): in-page bar and Find in Files polish in light/dark mode, `find.openResultIn` ergonomics, popup open/close motion.
- Editing (steps 10–11b): sheets, bracket highlight, Return/Tab with IME and dead keys, undo across text, file operations and sidebar close, Option-as-Meta.
- Physical trackpad: swipe spring-back, Hide latch, Git badge hit area, pin/unpin hover, drag-to-sort, title-bar dragging.
- Light mode: Git and highlight colors, sidebar badges, Settings.
- Real remotes (HTTPS keychain, SSH passphrase), Finder launch prompts, disk sync with real agents and Git, and an optional live Claude run at step 18.

## Log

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
