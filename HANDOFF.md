# Implementation handoff

## Current state

About 3 KB: what the next agent needs today. Durable findings go in `.agents/skills`, decided design in DESIGN.md, history in the log and `docs/archive/HANDOFF.md`.

- **Done** — Steps 1–16 complete; Step 17 (Chats & AFM adapter) **part 1 done** (committed through `f1f325a`): chat entries, chat view, fixture + on-device adapters, Help passages. Part 2a **chat profiles done** (`8335bee`). Part 2b Find/Problems attachments (`0743878`), 2c intent-preview chat target (`4186a37`), 2d project plan (`c828128`), follow-ups (`9ff3963`), 2e chat persistence (`6157346`) — **step 17 complete**. Then `18` Claude Code → `19` Codex → `19b` Antigravity → `20` Orchestration. Repo `icui/pre` (`origin`, SSH).
- **AFM3 (Step 16)** — `InterfaceIntelligence.swift`, `AFM3Intelligence.swift` (curated / AFM3 / fixture providers). Surfaces: sidebar smart boost (deferred while `heldSidebarOrder != nil`), unified-input Intent Preview (Tab or 180 ms auto-trigger `intelligence.intentAutoTrigger`, confirm before acting), Find in Files proposals + bounded reordering. Details in the interface-intelligence skill.
- **Terminal, Tasks & Worktrees (13–15)** — Vendored SwiftTerm (`Vendor/SwiftTerm`); terminals ⌘J/⌃`; tasks `.pre/tasks.json` + global, Problems ⇧⌘M; right-click menu in terminal and task views (`PreTerminalView.menu(for:)`); terminal/task selections suggest `.selection` chat pills; Worktrees entry (`WorkspaceRegistry` one window per main folder).
- **Command search** — ⌘L enumerates available `EditorCommand` cases and merges native menu actions. Ordinary window menu items use `windowCommandButton`.
- **Projects** — Finder drops on the app icon open workspace folders. Drops on a window and File › Open… (⌘O) open internal or external files and folders as entries in the current window. Single-click opens files in all four explorer modes. File and folder drags accept sidebar insertion slots for pinning and the entire dynamic section for a temporary first position. Folders open as dynamic **Folder** entries (`.folder`, 3 visible by default via `sidebar.visibleRecentFolders`) by drag, right-click › Open, or ⌘L `path/`.
- **Help** — In-window `UserGuide` entry from bundled `docs/help/` (copied to `Help/`); update the matching topic with user-facing changes. Chats get passages via `HelpContextSelector`.
- **Chat context** — Other open panes and popups suggest context automatically. Editor selection or buffer text, Find, Problems, Plan and output views contribute snapshots. Other views contribute their titles. Click a context pill to toggle its pin (archive v2). Unpinned pills have a light fill and dashed border. A pinned excerpt and a different live selection in the same file can appear together. The × dismisses the suggestion until its source view reopens. Manual context from **+**, Add to Chat, Use Again and explicit New Chat actions starts pinned. Unpin it to keep it for the next message. Optional semantic suggestions remain in PLAN step 25.
- **Chats (Step 17 part 1)** — `ChatSessions.swift` (`ChatSession`/`ChatSessions`, badge mapping, queue, `ChatSegment` fences), `ChatAdapters.swift` (`ChatAdapter`, `FixtureChatAdapter`, `OnDeviceChatAdapter` streaming snapshots→deltas, `ChatPromptBuilder` bounded to `contextSize` − 1024 reply tokens, ¼ reserved for history), `HelpContext.swift` (`HelpContextSelector`: needs a title/heading word hit and score ≥ 4). App: `ChatsUI.swift`; sidebar **Chat** launcher (shown while no chat is active, like Terminal), File › New Chat ⌘K (global scope; terminal ⌘K stays Clear Screen); chats open split right of a focused file (`DefaultLocation`). Profiles (`ChatProfiles.swift`): built-in Ask/Plan/Fixture + `agent.chatProfiles` (objectList, workspace scope; same name replaces a built-in), default `agent.chatProfile`; composer menu switches profile (same provider only after the first message); Plan profile replies are saved by `ProjectPlan` to `.pre/plan.md` (Plan entry, `PlanUI.swift`). Chats persist per folder in `.pre/chats/<n>.json` (`ChatArchive.swift`). × / ⌘W ends or resets what a view shows (`ViewCloseAction`; asks only for running or unsaved work); − minimizes; popups only dismiss.
- **Next** — PLAN step 18 (Claude Code adapter): add a `claude` `ChatProvider` implementing `ChatAdapter` over the process runner and `ClaudeEventParser`, tested only with recorded fixtures/fixture scripts (never automated live prompts); extend `ChatArchive` (currently v2) with the CLI session ID for `--resume`. Works when `scripts/test.sh` replays a recorded Claude stream into a chat transcript and, in `build/Pre.app`, a Claude profile chat shows a missing-login button when signed out.
- **Temporary items** — `docs/TEMPORARY.md` lists prototype menus, the Fixture chat profile (kept for now, human 2026-11-25), debug/test defaults and migration code; AGENTS.md requires adding new ones there.
- **Policies & Toolchain** — Never run automated prompts through `claude`/`codex` CLIs (on-device AFM3 is fine). Keep builds in `build/Pre.app`; quit Pre before `open build/Pre.app` and at task end. Numbers before pictures, cropped captures, max 3 visual rounds. Sidebar icons gray; color = state; springs bounce 0; unified 3-level `PaneSurfaces.swift`; bundle ID `dev.ccui.pre`, `"Pre Local Signing"`, target macOS 26; macOS 27.2.1, CLT, Swift 6.4.2, SDK 27.2 (no `@State`, `@Entry`, `#Preview`, SwiftPM plugins, or Metal).

**Needs human check (carried forward; details in log)**
- Step 17 profiles: Settings › Agents › Chat Profiles Add Profile / Customize / edit fields / remove (writes `agent.chatProfiles`); a custom profile's instructions changing an on-device reply.
- Step 17 part 1: chat view light/dark look, streaming scroll feel, New Chat with Selection pill (`Math.swift:1–3`) from a real editor selection, swipe-left on chat rows.
- Step 16 (AFM3): light/dark polish of Intent Preview, Settings `PreSettingProposalBanner`, Find `PreFindProposalBanner` & `Relevance` toggle/reasons; sidebar hover deferral feel.
- Steps 10–15: light/dark unified pane surfaces & lighter inputs, Worktrees/Merge/Cherry-Pick, swipe/hover feel, slim terminal scroller, IME/dead keys, real remotes, disk sync with agents/Git.

## Log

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
