# Implementation handoff

## Current state

Keep this block short (about 3 KB): what the next agent needs today. Durable findings belong in `.agents/skills`, decided design in DESIGN.md, and history in the log below and in `docs/archive/HANDOFF.md` (planning through step 2 follow-ups, plus the full old Current state).

- **Last verified step** — Step 9 (Settings) is complete: extensible, schema-driven, layered JSONC settings (`EditorCore` + live `FolderWatcher` reload + per-window/per-language editor application) presented inside the workspace window as a dynamic `Settings` smart-entry popup (`⌘,`) with a two-column searchable form, `Global | Workspace` scope switcher, expand-to-split/pin support, and AFM3 key-highlight hook. `scripts/test.sh --no-parallel` (251 tests in 25 suites) and `scripts/build-app.sh` passed.
- **Next** — Begin PLAN.md step 10 (Command system and deterministic unified input): add a `CommandRegistry` in `EditorCore` (id, title, category, arguments, default shortcut, availability check) with user keybinding overrides registered through `SettingsRegistry` (reporting conflicts, never silently dropping them). Wire menus, context menus, and the unified input box popover sheet to instant deterministic matches (commands, fuzzy file paths across main + reference folders, smart entries including hidden persistent ones, file creation; `/` forces commands) and add **Just type** as the last responder so editors/IMEs keep their keys and Esc returns focus. It works when `scripts/test.sh` covers fuzzy ranking, availability, keybinding overrides/conflicts, and in `build/Pre.app` ⌘K runs commands, opens files by partial path, restores hidden entries, updates menu shortcuts on rebind, and Just type works from Home without hijacking editor typing.
- **Plan order** — Reordered 2026-11-23: core editor (steps 9–15: settings, commands, editing, find, terminal, tasks, worktrees), then AFM3 (16), then agents (17–20). See PLAN.md. Private repo `icui/pre` (`origin`, SSH).
- **Agent CLI policy** — **Never send automated prompts through the user's subscription-backed `claude`/`codex` CLIs** during development or tests (burns quota and may violate provider terms). Use offline `--help`/`--version`/schema inspection and fixture scripts/streams; leave live runs with real accounts to the human.
- **Verification budget** — Numbers before pictures, cropped captures, and hand a visual problem to the human after three build-and-look rounds (native-editor skill). Quit Pre at the end of every agent task.
- **Decisions to keep** — Sidebar icons gray; color means state only. Every spring has bounce 0; card content never scales above 1; UI zoom-ins use Core Animation (`CoreAnimationCardOpener`). Left swipe on a persistent entry latches Hide (Remove for a reference). Input box in the main area's title bar (⌘K, Esc returns focus through `WorkspaceWindowModel.escape()`). One window per main folder, references in `.pre/references.json`. Bundle ID `dev.ccui.pre`, identity "Pre Local Signing", target macOS 26 (gate 27 APIs with `#available`).
- **Toolchain** — macOS 27.2.1, Command Line Tools, Swift 6.4.2, SDK 27.2. `@State`, `@Entry` and `#Preview` don't compile here (native-editor skill).
- **Open questions** — See DESIGN.md Open questions.

**Needs human check (carried forward)**
- Physical trackpad: swipe spring-back and sidebar toggle settle without bounce; swipe after a drop; Hide latch feels like Save/Discard; normal-speed opening/minimize feel; hovering, clicking, and starting a right-swipe on the full-height trailing Git status badge hit area vs. the row body; button-only hover pin/unpin icon swap, leading-icon pill click feel, and persistent-entry drag-to-sort feel (reordering inside sidebar vs. dragging out to main area).
- Proxy icon doesn't flash when collapsing the sidebar; window dragging by the title bar.
- Disk sync against real agent or Git workflows; disk banner in light mode and narrow popups.
- Marked text with an input method in a highlighted editor.
- Light mode: Git colors, highlight colors (teal, orange) on real projects, selected-row file badge, clickable Git badge hover pill, leading hover pin/unpin icon & pill, persistent drag-sort insertion indicator, in-window two-column Settings popup & docked view (Global/Workspace scope switcher, search filter, Overridden/Global-only pills, narrow-split collapse).
- Changes: Fetch/Pull/Push icons and the Merging row; a real authenticated remote (HTTPS keychain, SSH key with passphrase).
- Finder double-click launch shows no unexpected filesystem prompts.
- Step 8 / 18: When ready on your own account at Step 18, optionally verify a live Claude `Edit` + `--resume` + host `can_use_tool` run (the spike recorded Claude `Read`, 429 rate-limit, missing-login, and `initialize`/SIGTERM live before the 5-hour Pro quota hit 100%, and used schema-matched supplements for `Edit` and `can_use_tool`).

## Log

Older entries are in `docs/archive/HANDOFF.md`.

## Step 9 · In-window Settings smart-entry popup & two-column layout · 2026-11-23

**Request** — Move Settings out of a separate macOS `Settings` scene into the main window as a popup by default (`⌘,` / `Pre › Settings…`) with a sidebar smart entry, two-column searchable layout, and room for Step 16 AFM3 visual setting proposals.

**Changed** — `PLAN.md` (Native behavior checklist + Step 9) and `DESIGN.md` (§6 Main area `**Settings.**`): updated design and plan to specify Settings as a dynamic in-window smart entry opened as a popup by default. `Sources/EditorCore/SmartEntry.swift`, `WindowFolders.swift`: added `SmartEntry.Kind.settings`, `SmartEntry.settingsID`, `SmartEntry.settings(pinned:)`, and `WindowFolders.isSettingsShown` (works with or without a main folder). `Tests/EditorCoreTests/SettingsTests.swift`: added `settingsSmartEntryLifecycle` covering Home/workspace visibility, pinning, left-swipe actions, sidebar close/undo with popup restoration, and `DefaultLocation`. `Sources/Pre/PreApp.swift`, `WorkspaceCommands.swift`, `WorkspaceRegistry.swift`: replaced the SwiftUI `Settings` scene with `SettingsCommands` (`CommandGroup(replacing: .appSettings)`, `⌘,`), routing to the focused/active window or opening a Home window with Settings when zero windows are open (`requestOpenSettingsOnNextWindow` / `consumePendingOpenSettings`). `Sources/Pre/SmartEntrySidebar.swift`, `MainArea.swift`, `WorkspaceWindow.swift`, `SettingsManager.swift`: mapped `.settings` to `"gearshape"` (has `.fill` variant), rendered `SettingsView(window:store:)` in `MainArea`, added `WorkspaceWindowModel.showSettings(focusKey:scope:)`, `settingsViewState` (`SettingsViewState`), `dismissSettingsPopupIfOpen()`, `.pre/main-area.json` restore support for docked/pinned Settings, and `SettingsManager.setWorkspace`/`resetWorkspace`/`revealWorkspaceSettingsInFinder` (dismissing the Settings popup before `Open JSON` opens the file). `Sources/Pre/PopupLayer.swift`: extracted shared `CardHeaderCapsule` / `CardHeaderCapsuleStyle` / `CardHeaderCapsuleDivider` from `FileModePicker` and added `SettingsHeaderControls` (standalone `FlatToolbarButtonStyle` `curlybraces` Open JSON and `folder` Reveal in Finder buttons to the left of the `Global | Workspace` scope toggle inside `CardHeaderCapsule`) directly in `EntryCardContent`'s card title bar next to Expand/Close. `Sources/Pre/SettingsView.swift`: removed the redundant top sub-bar and refactored into an adaptive two-column searchable native SwiftUI form (`≥ 500 pt`: 178 pt left search + category sidebar + active file footer, right grouped `Form` with `ScrollViewReader`; `< 500 pt`: compact top search + segmented category picker), direct `.pre/settings.json` editing (`Overridden` pill + `Reset`), `"Global only"` disabled controls with `"Edit in Global"` link in Workspace scope, and `settingRowHighlight(key:highlightedKey:)` hook for Step 16 AFM3 visual confirmation.

**Verification** — `scripts/test.sh --no-parallel`: 251 tests in 25 suites passed (8.166 s), including `settingsSmartEntryLifecycle`. `scripts/build-app.sh` built and signed `build/Pre.app` (exit 0). Verified live in `build/Pre.app` with isolated `-PreSettingsPath /tmp/pre-step9-popup/global.json`: (1) `⌘,` inside `ws-a` kept window count at 1, added the dynamic `Settings` sidebar entry, and opened Settings as a popup (`Expand Popup to View` enabled; `build/screenshots/settings-popup.png`); (2) switching to `Workspace` scope disabled `On-Device Model` (global-only), kept `Keep .pre/ out of Git` enabled, and decrementing `Tab Width` (`4 -> 2`) in `Editor` wrote `ws-a/.pre/settings.json` (`{ "editor.tabSize" : 2 }`) while leaving `global.json` at `4` and showing `Overridden` + `Reset` (`build/screenshots/settings-popup-v2.png`); (3) typing `"tab"` into `PreSettingsSearchField` filtered down to `Tab Width` (`foundTab=1`, `foundWrap=0`); (4) `⌘Return` expanded the popup into a docked view, and `Open JSON` opened `settings.json`; (5) closing all windows (`zeroWins=0`) and triggering `Pre › Settings…` opened a new Home window (`Pre`) with the Settings popup presented (`Expand Popup to View` enabled). Quit Pre and verified exit (`pgrep -x Pre` empty); removed `/tmp/pre-step9-popup`.

**Needs human check** — Visual review of the in-window Settings popup and docked split view in light and dark mode, narrow-split collapse (`< 500 pt`), scrolling feel across categories, and physical trackpad swipe-to-minimize / expand gestures on the Settings popup.

**Note** — Removed the redundant outer `ScrollView` around macOS `Form { ... }.formStyle(.grouped)` so the grouped form fills the card edge-to-edge without nested scroll views.

**Next** — Step 10 (Command system and deterministic unified input); see Current state.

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

## Sidebar · Button-only hover for pin/unpin icon · 2026-11-23

**Request** — Change the pin button visibility from hover anywhere on the entry to hover on the button only.

**Changed** — `Sources/Pre/SmartEntrySidebar.swift`: collapsed `PinInteractionState` to `isHovered` + `isPressed`, simplified `PinButtonHitRepresentable.HitView` (`setHovered(_:)`, syncing hover via `SwipeController.updateSidebarHover` on drag-cancel `endPress`), and updated `LeadingEntryIcon` so `showsPin` activates only on button hover or press (`interaction.isHovered || interaction.isPressed`). `Sources/Pre/SwipeController.swift`: removed whole-row pin hover tracking (`hoveredRowPinView`, `hoveredRowID`, `pinButtonView(for:in:)`, and `insets` parameter on `clippedWindowFrame`), tracking only `hoveredPinView` inside `updateSidebarHover`/`clearAllSidebarHover`. `DESIGN.md` §2: updated **Pin and unpin** to describe button-only hover.

**Verification** — Built `build/Pre.app` (`scripts/build-app.sh`, exit 0). Launched `build/Pre.app --args -PreSidebarFixture midTask -PreSwipeDebug YES` and verified via AX + pointer moves on `Tokens.swift` (`Pin Tokens.swift` frame `(9.5, 283.0, 33.0, 32.0)`): hovering title `(82.5, 299)` and 2 pt right of button `(44.5, 299)` kept pin hover `nil`; hovering button center `(26.0, 299)` and leading margin `(11.5, 299)` set `pin hover -> file.Tokens.swift`; returning to title cleared `pin hover -> nil`; drag-canceling from button to title cleared hover without pinning; clicking button pinned `Tokens.swift` (`Unpin Tokens.swift`) and refreshed hover onto `Lexer.swift` after layout. Quit Pre and verified exit (`pgrep -x Pre` empty).

**Needs human check** — Button-only hover pin/unpin feel and hit-area ergonomics on a physical pointer.

**Note** — Uncommitted per standing rule ("commit only when the human asks").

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

## Plan · Core editor before agents · 2026-11-23

**Request** — Finish core editor functions before agents so the agent design sees a complete editor: settings, commands, terminal, build tasks and worktrees. Then: "proceed with the recommendation", and add AFM integration before the remote agents and in find in files.

**Changed** — `PLAN.md`: steps 5–7 moved to `docs/archive/PLAN-completed-steps.md`. The remaining steps were renumbered 8–23 (see Current state › Plan order). Old step 8 is split into the spike (8) and the chat UI (17). Old step 17 is split into deterministic ⌘K and Just type (10) and AFM3 (16). Project-wide search left the non-goals (replace stays out). The Foundation now lists three model uses. `DESIGN.md`: model uses include find-in-files search proposals (a new row in the Intelligence table), worktrees open in their own window, and the terminal embeds SwiftTerm. Step references were updated in `PreFolder.swift`, `WorkspaceWindow.swift`, `UnifiedInputBox.swift` (comments only) and the interface-intelligence skill.

**Verification** — Documentation only; no build or tests run.

**Note** — Decisions from this conversation: SwiftTerm becomes the first bundled dependency (confirm it builds with the Command Line Tools at the start of step 13). Each worktree opens in its own window. Settings are layered JSON files (defaults, then global, then `.pre/settings.json`), and the Settings scene edits the global file. Find-in-files AFM3 only proposes a search for the user to edit and run, and may reorder result files. It never waits on the model or invents results.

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

## Step 7 · Commit modes · 2026-11-23

**Request** — Add commit modes to the commit box (amend, auto add, auto stage and so on), based on the most common usage patterns, in one intuitive design.

**Design** — Modelled on VS Code's smart commit, GitHub Desktop's undo, and the amend checkbox in Xcode, Fork, Tower and Sublime Merge. One button whose title and caption say exactly what it will do, including what is left out. Scope: Automatic (default: staged if anything is staged, else every tracked change; never sweeps in new files), Staged Only, All Tracked Changes (`commit --all`, "auto stage"), All Including New Files (`add --all` first, "auto add"). Amend fills an empty field with the last message (unchecking removes an unedited prefill). With Automatic it only adds staged files, so with nothing staged it rewords. The caption warns “Already pushed, so you’ll need to force push.” when the branch isn't ahead of its upstream. The ⋯ menu has Sign Off (`--signoff`) and Skip Hooks (`--no-verify`); active options are listed in the caption. After a commit, the caption reads “Committed abc1234. Undo”. Undo runs `reset --soft` to the previous HEAD (`update-ref -d HEAD` after a first commit), keeps the changes staged, and returns the message to the field (not after an amend). Options are kept for the window's session. DESIGN.md §Main area has a short **Committing** paragraph.

**Changed** — `Sources/EditorCore/GitCommit.swift`: `CommitScope`, `CommitOptions`, `CommitHead`, `CommitPlan`, `GitCommit.plan(message:status:options:head:)`, `undoArguments(previous:)` and `GitStatus.headIsPushed`. `Sources/Pre/GitWorkspace.swift`: `commit()` follows the plan, plus `setAmend(_:)`, `undoLastCommit()`, `MadeCommit`, `GitWorkspace.head` and the new `CommitBox` layout. `Sources/Pre/WorkspaceWindow.swift`: `commitOptions`, `lastCommit` and `amendPrefill`.

**Verification** — `scripts/test.sh`: 202 tests passed, including `commitScopesTakeInWhatTheySay`, `amendsRewordsAndUndoes` and `undoesTheFirstCommitAndReadsPushState`, all against real repos. In `build/Pre.app` with `/tmp/pre-cmodes`, with `u.txt` modified and `n.txt` new and nothing staged, the box showed “Automatic: All”, “Commit All” and “1 changed file, new files left out”. ⌘Return committed only `u.txt`. The caption showed “Committed cc57f6b. Undo”, and clicking Undo returned the branch to `base` with `u.txt` staged and “edit u” back in the field. After committing again, checking Amend filled “edit u” and the button became Amend. Replacing the text and pressing ⌘Return reworded the commit in place (`a95a65b edit u, reworded`). With an MM `u.txt`, the box read “Automatic: Staged” and “1 staged file, other changes left out”. Choosing All Including New Files showed “2 files, including 1 new”, and committing took `n.txt` plus the worktree `u.txt` (3), leaving the tree clean. Quit Pre and verified exit.

**Needs human check** — The look of the controls row (scope menu, Amend, ⋯, button) and the accent Undo link (changed after the last capture). Whether Automatic should be the default for you. Sign Off, Skip Hooks and the pushed-amend warning were tested only in `EditorCore`, not in the app.

**Note** — Once, `osascript … quit` returned but Pre kept running with no sheet. A second quit worked, and the cause is unknown. If a scripted quit hangs, retry the quit rather than waiting forever. Commit & Push belongs with the push work.

**Next** — Fetch, Pull and Push; see Current state. Add Commit & Push to the ⋯ menu once push exists.

## Step 7 · Delete branch · 2026-11-23

**Request** — Add deleting branches (it wasn't in PLAN step 7; now added there).

**Changed** — `Sources/EditorCore/GitBranch.swift`: `deleteArguments(_:force:)` (`branch -d|-D -- name`) and `failedAsUnmerged(_:)`. `listArguments` now uses `%(refname:lstrip=2)`, because `refname:short` gave `heads/work` when a tag shared the branch name, which broke switching to or deleting it. `Sources/Pre/GitWorkspace.swift`: `deleteBranch(_:)` and a Delete Branch submenu in the branch menu. The discard confirmation sheet became the shared `confirmDestructive`, with Cancel as the Return default. The Delete Anyway prompt clears the refused-delete error first so nothing stale shows after Cancel.

**Verification** — `scripts/test.sh`: 199 tests passed, including `listsAndDeletesBranchesRefusingUnmergedUntilForced` (a tag sharing a branch name, a merged delete, an unmerged refusal then `-D`, and the current branch refused for another reason). In `build/Pre.app` with `/tmp/pre-branches` (`main` current, `merged`, unmerged `work` plus a `work` tag), branch menu › Delete Branch › work: Cancel kept it. Delete showed “work” has commits that aren’t merged / Delete Anyway, and Cancel kept it with no error row. Repeating with Delete Anyway removed it. Deleting merged took one confirmation. `git branch` ended with only `main`. Quit Pre and verified exit.

**Needs human check** — Whether a submenu is the right place for delete, versus a context menu on each branch.

**Next** — Fetch, Pull and Push; see Current state.

## Step 7 · Create and switch branches · 2026-11-23

**Request** — "yes" to starting branches after commit.

**Changed** — New `Sources/EditorCore/GitBranch.swift`: `listArguments`/`names(_:)` (NUL-separated `for-each-ref`), `switchArguments(_:)` (`switch --no-guess -- <name>`) and `createArguments(_:)` (`switch --create`, nil for blank or dash-led names). In `Sources/Pre/GitWorkspace.swift`, `GitWorkspace.branches` is filled during `refreshGit`, `switchBranch(_:)` runs the switch, `newBranch()` shows an NSAlert sheet with a text field (Create/Cancel), and the Changes view's branch line is a borderless `Menu` with checked branch toggles, a divider and New Branch…. Ahead/behind text sits beside it in secondary color. New `scripts/ax-menu.swift` drives such menus.

**Verification** — `scripts/test.sh`: 198 tests passed, with two new ones (create `feature/x`, list, a switch blocked by a local edit, switch back; dash-led names rejected). In `build/Pre.app` with `/tmp/pre-branch`, the menu listed `main ✓` and New Branch…. Creating `feature` made `git branch --show-current` print `feature` and the menu showed `feature ✓`. Choosing `main` switched back. With `a.txt` committed differently on `feature` and edited locally on `main`, choosing `feature` showed Git's "would be overwritten by checkout … Aborting" in the error row, stayed on `main` and kept ` M a.txt`. Naming a branch `bad name` showed "fatal: 'bad name' is not a valid branch name" and created nothing. I quit Pre and checked that it exited. (A Pre the human launched during the session was quit under standing permission, so the new build could be checked.)

**Needs human check** — The look of the branch menu (icon plus chevron) above the commit box. Return in the New Branch sheet creating the branch (driven with Return here, so likely fine) and Esc cancelling. Switching with many branches (no search or scrolling yet).

**Note** — Only local branches are listed; checking out a remote-only branch waits for fetch/pull/push. No delete or rename. Detached HEAD shows `(detached) <oid>` in the menu label and nothing checked.

**Next** — Fetch, pull and push; see Current state.

## Step 7 · Commit from Changes · 2026-11-23

**Request** — Proceed on step 7 (Next: commit from the Changes view).

**Changed** — New `Sources/EditorCore/GitCommit.swift`: `arguments` (`commit --quiet --cleanup=whitespace -F -`), `message(_:)`, `blocker(message:status:)` (conflicts, nothing staged, blank message) and `isBlank(_:)`. In `Sources/Pre/GitWorkspace.swift`, `runGitAction` now returns success, `commit()` runs the commit and clears `commitMessage` only if it succeeded and the text didn't change in the meantime. `CommitBox` (a vertical text field up to 8 lines, a caption with the staged count or the blocker, and a Commit button with ⌘Return) sits under the branch line. `WorkspaceWindow.swift` holds `commitMessage`/`isCommitting` on the model, so the draft survives the view closing.

**Verification** — `scripts/test.sh`: 196 tests passed, including three new ones in `GitIndexCommandTests` (only staged files are committed and the message `-n #12 Fix` plus a body is kept as typed; blockers for unstaged-only and conflicted status; first commit). In `build/Pre.app` with `/tmp/pre-commit` (`staged.txt` staged, `unstaged.txt` unstaged), I opened Changes, typed `-n Commit staged only` and pressed ⌘Return. `git show --name-only HEAD` listed only `staged.txt`, `unstaged.txt` stayed ` M`, the field cleared to its placeholder, the caption read “Stage changes to commit.”, the badge went 2 → 1, and the sidebar listed the new commit above `base`. Then, with a pre-commit hook that exits 1 and `unstaged.txt` staged, typing `Second` and pressing ⌘Return showed “hook says no” in the error row, kept `Second` in the field and made no commit. I quit Pre and checked that it exited.

**Needs human check** — The commit box's look and placement above the groups. Multi-line entry (Return in the field, ⌥Return for a newline) wasn't exercised. ⌘Return when two Changes views are open (a pane and a popup) wasn't exercised.

**Note** — Messages aren't comment-stripped, so `#` lines are kept. No amend, sign-off or AI-prefilled message yet (prefill belongs to step 17 and stays user-confirmed).

**Next** — Branches; see Current state.

## Step 7 · Discard with confirmation · 2026-11-23

**Request** — Continue step 7: discard changes with confirmation.

**Changed** — New `Sources/EditorCore/GitDiscard.swift`: `restore(_:)` builds `git restore --worktree --` for tracked unstaged files (both paths for a worktree rename, skipping conflicts and untracked), `untracked(_:)` lists files to trash, `hunkArguments` reverses one hunk with `git apply -R -`, and `prompt(for:)`/`hunkPrompt(file:)` give the alert text. `Sources/Pre/GitWorkspace.swift` adds `discard(_:)`, `discardHunk(_:file:)` and a warning sheet with a destructive confirm button. Cancel is the Return default so Return never destroys work. UI: an `arrow.uturn.backward.circle` button and a Discard Changes… menu item on Unstaged/Untracked rows, Discard All… in those headers, and Discard Hunk… beside Stage Hunk in unstaged diffs, including the file card's Unstaged segment. Untracked files go through `FileManager.trashItem`; failures show in the Changes error row.

**Verification** — `scripts/test.sh`: 193 tests passed, including three new ones in `GitIndexCommandTests` (an MM file keeps its staged half and the untracked file is left alone, a single hunk is discarded, prompt text). In `build/Pre.app` with `/tmp/pre-discard` (`mm.txt` MM, `new.txt` untracked), the row's discard button showed “Discard changes to “mm.txt”?” / “Unstaged edits will be lost. Staged changes are kept.”. Cancel left `MM` with both diffs. Discard left `M ` with the file at its staged content, and the view refreshed. Untracked new.txt showed “Move to Trash” and left the status (listing `~/.Trash` isn't permitted from the terminal). Discard Hunk… in the Unstaged segment restored the file to its staged content. Quit Pre and verified exit.

**Needs human check** — That Return in the discard sheet cancels (set in code, not exercised). Whether the uturn icon beside the stage button reads clearly. That an open, unmodified editor on a discarded file reloads through disk sync.

**Note** — Discard never touches the index; Staged rows have no discard. Conflicted files are excluded.

**Next** — Commit from the Changes view; see Current state.

## Sidebar · Neutral icons · 2026-11-23

**Request** — The per-kind colors (orange Swift, purple chats, indigo builds) seemed arbitrary and confusing to new users.

**Changed** — Removed `SmartEntry.iconStyle`. `SmartEntryRow` draws every icon in `.secondary`, or white on an emphasized selection. DESIGN.md §Sidebar now says the symbol shape identifies the kind and color appears only for state.

**Verification** — `swift build` and `scripts/build-app.sh` passed. Opened `build/Pre.app --args -PreSidebarFixture midTask` and cropped the sidebar. Every icon was gray, while badges such as needs-you, the failed build and `M` kept their colors. Quit Pre and verified exit.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Sidebar · Fixed icon colors · 2026-11-23

**Request** — Stop tying sidebar icon colors to the system accent color.

**Changed** — `SmartEntry.iconStyle` in `Sources/Pre/SmartEntrySidebar.swift` is now used in `SmartEntryRow`. Chats are purple, builds indigo and `.swift` files orange (matched on the URL, or the title when there's no URL). Everything else uses `.secondary` gray. Emphasized selection still draws icons white. The accent color remains for the selection pill, focus, drop targets and the needs-you badge. DESIGN.md §Sidebar records the rule.

**Verification** — `swift build` and `scripts/build-app.sh` passed. `open build/Pre.app --args -PreSidebarFixture midTask`, then cropped the sidebar to `build/screenshots/sidebar-icons.png`. Folders, Changes, terminal, commit and recently closed showed gray, chats purple, the build indigo, and Lexer.swift and Tokens.swift orange. Quit Pre and verified exit.

**Needs human check** — Whether the system purple for chats is too loud, and whether the orange Swift icon next to the orange `M` badge is acceptable. Light-mode colors weren't checked.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Step 7b follow-up · Xcode-style flat file chooser · 2026-11-23

**Request** — Make the File/Unstaged/Staged chooser look more like the latest Xcode toolbar groups, without much shadow; mostly but not fully flat.

**Changed** — `FileModePicker` in `Sources/Pre/PopupLayer.swift` is now SwiftUI instead of `NSSegmentedControl`. It's a capsule (white in light mode, 7% white in dark mode) with a 0.5 pt separator edge and a 6% black shadow with a 1.5 pt radius. Each 34 × 24 pt symbol shows a gray `.fill.secondary` pill when selected and a quaternary fill on hover. A thin separator sets the temporary Comparison segment apart. Tooltips, accessibility labels and the selected trait remain. DESIGN.md wording updated.

**Verification** — `swift build` and `scripts/build-app.sh` passed. In a scratch repo `/tmp/pre-seg` with an MM file, opened mm.txt. File › Compare with Last Commit showed four segments with the separator (dark crop `build/screenshots/seg-dark.png`). Relaunched with `-NSRequiresAquaSystemAppearance YES`. Clicking the Staged button through Accessibility selected its pill (`build/screenshots/seg-light.png`). Quit Pre and verified exit.

**Needs human check** — Whether the dark-mode lift (7% white) and the light-mode shadow are the right strength, given that the white capsule sits on a white pane header in light mode.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Step 7b follow-up · Native file-mode chooser · 2026-11-23

**Request** — Use Xcode as a reference for a more native file segment.

**Changed** — The shared pane and popup header in `Sources/Pre/PopupLayer.swift` uses a select-one AppKit segmented control with SF Symbols, per-segment tooltips and accessibility descriptions. The design reference is Apple’s [Xcode 27 editor-mode chooser at 1:40](https://developer.apple.com/videos/play/wwdc2026/258/?time=100). DESIGN.md records the presentation.

**Verification** — `scripts/build-app.sh` produced the signed bundle. Opened a scratch MM file from Changes. System Events reported File, Unstaged and Staged at 90 × 24 pt with Unstaged selected. Clicking Staged selected its segment and showed the staged edit. File › Compare with Last Commit selected the temporary fourth segment at 120 × 24 pt. Clicking File returned the editable text area. Inspected one crop via `scripts/capture-window.sh /tmp/pre-picker-toolbar.png 892,48,185,42`. Quit Pre and verified exit.

**Needs human check** — Whether the dashed and checked square icons communicate Unstaged and Staged at a glance.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Design · Future file viewing modes · 2026-11-23

**Request and decision** — Recorded the preference for adding new file viewing modes to the file pane’s segmented control in DESIGN.md, with Staged and Unstaged as the precedent and Markdown preview as a future example.

**Verification** — Reviewed the file-pane paragraph and ran `git diff --check` successfully.

**Next** — Continue step 7 with discard confirmation and verify Cancel and Discard on a partially staged file.

## Step 7b follow-up · File view segments · 2026-11-23

**Request** — Unify file editing and staged/unstaged review in a segmented file card and keep the combined comparison in the File menu.

**Changed** — `FileViewMode` in EditorCore defines which segments appear. `PopupLayer.swift` renders the shared picker, `MainArea.swift` renders the selected representation and `WorkspaceWindow.swift` remembers the selection per file within the window. Hunk actions use the existing Git diff implementation. DESIGN.md records the file-card behavior.

**Verification** — `swift build`, `scripts/test.sh` (190 tests) and `scripts/build-app.sh` passed. In the signed bundle, clicked the Unstaged row of an MM file, then Stage Hunk. The same card showed “No unstaged changes.” and Git reported only staged edits. Clicked Staged, saw both added lines, invoked File › Compare with Last Commit, then clicked File and verified the editable text area returned. Clicked the Staged row and used its Open as Popup menu item, verifying the staged patch and picker in both placements. Quit Pre and verified exit.

**Needs human check** — Segment fit in very narrow split panes and popups.

**Note** — Comparison appears as a segment only while selected. Files outside the opened main folder still use the standalone Git diff. Markdown preview is a future representation.

**Next** — Add discard with confirmation in Changes. Verify Cancel preserves both diffs of an MM file and Discard removes only its unstaged edits in a scratch repo.

## Step 7b · Stage and unstage a hunk · 2026-11-23

**Request** — Proceed with the hunk-staging increment of step 7.

**Changed** — `GitHunkPatch` in EditorCore preserves the patch bytes for the selected hunk. The Staged and Unstaged diff views in `GitWorkspace.swift` send the patch to Git on stdin and refresh after completion. Buttons appear on complete text patches with supported file headers. Rename and mode-change patches keep their whole-file controls.

**Verification** — `swift build`, `scripts/test.sh` (189 tests), and `scripts/build-app.sh` passed. In the signed bundle, opened Changes and used the file row’s Open Unstaged Diff menu item on an MM file with two unstaged hunks. Pressed the first Stage Hunk button via Accessibility. The view refreshed to one button. `git status --short` remained MM, `git diff --cached` contained only the line 2 edit and `git diff` contained only the line 38 edit. Open Staged Diff showed one button. Pressed Unstage Hunk, saw “No differences.” and verified both edits remained in the worktree. Quit Pre and verified exit.

**Needs human check** — Hunk control spacing in narrow popups.

**Note** — Whole-file staging and the combined file preview retain their prior behavior.

**Next** — Implement discard with confirmation and check Cancel and Discard against an MM file with independent staged and unstaged edits.
